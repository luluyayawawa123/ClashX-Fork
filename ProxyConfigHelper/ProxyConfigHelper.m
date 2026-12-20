//
//  ProxyConfigHelper.m
//  com.west2online.ClashX.ProxyConfigHelper
//
//  Created by yichengchen on 2019/8/17.
//  Copyright © 2019 west2online. All rights reserved.
//

#import "ProxyConfigHelper.h"
#import <AppKit/AppKit.h>
#import "ProxyConfigRemoteProcessProtocol.h"
#import "ProxySettingTool.h"
#import "TunnelConfig.h"
#import <net/if.h>
#import <Security/Security.h>
#import <unistd.h>

@interface ProxyConfigHelper()
<
NSXPCListenerDelegate,
ProxyConfigRemoteProcessProtocol
>

@property (nonatomic, strong) NSXPCListener *listener;
@property (nonatomic, strong) NSMutableSet<NSXPCConnection *> *connections;
@property (nonatomic, strong) NSTimer *checkTimer;
@property (atomic, assign) BOOL shouldQuit;
@property (nonatomic, strong) NSTask *tunnel;
@property (nonatomic, strong) NSXPCConnection *owner;

@end

@implementation ProxyConfigHelper
- (instancetype)init {
    
    if (self = [super init]) {
        self.connections = [NSMutableSet new];
        self.shouldQuit = NO;
        self.listener = [[NSXPCListener alloc] initWithMachServiceName:@"com.west2online.ClashX.ProxyConfigHelper"];
        self.listener.delegate = self;
    }
    return self;
}

- (void)run {
    [self.listener resume];
    self.checkTimer =
    [NSTimer timerWithTimeInterval:5.f target:self selector:@selector(connectionCheckOnLaunch) userInfo:nil repeats:NO];
    [[NSRunLoop currentRunLoop] addTimer:self.checkTimer forMode:NSDefaultRunLoopMode];
    while (!self.shouldQuit) {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:2.0]];
    }
}

- (void)connectionCheckOnLaunch {
    @synchronized (self.connections) {
        if (self.connections.count == 0 && !self.tunnel) self.shouldQuit = YES;
    }
}

// The installer records both architecture hashes of the authorized app.
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)newConnection {
    NSString *requirement = NSProcessInfo.processInfo.environment[@"CLASHX_CLIENT_REQUIREMENT"];
    if (!requirement.length) return NO;
    if (@available(macOS 13.0, *)) {
        [newConnection setCodeSigningRequirement:requirement];
    } else {
        SecRequirementRef req = NULL;
        SecCodeRef code = NULL;
        NSDictionary *attributes = @{(__bridge NSString *)kSecGuestAttributePid: @(newConnection.processIdentifier)};
        BOOL valid = SecRequirementCreateWithString((__bridge CFStringRef)requirement, 0, &req) == errSecSuccess &&
            SecCodeCopyGuestWithAttributes(NULL, (__bridge CFDictionaryRef)attributes, 0, &code) == errSecSuccess &&
            SecCodeCheckValidity(code, 0, req) == errSecSuccess;
        if (req) CFRelease(req);
        if (code) CFRelease(code);
        if (!valid) return NO;
    }
    newConnection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(ProxyConfigRemoteProcessProtocol)];
    newConnection.exportedObject = self;
    __weak NSXPCConnection *weakConnection = newConnection;
    __weak ProxyConfigHelper *weakSelf = self;
    newConnection.invalidationHandler = ^{
        NSXPCConnection *client = weakConnection;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (client && weakSelf.owner == client) [weakSelf endTunnel];
            @synchronized (weakSelf.connections) {
                if (client) [weakSelf.connections removeObject:client];
                [weakSelf connectionCheckOnLaunch];
            }
        });
    };
    @synchronized (self.connections) {
        if (self.shouldQuit) return NO;
        [self.connections addObject:newConnection];
    }
    [newConnection resume];
    return YES;
}

- (void)endTunnel {
    NSTask *task = self.tunnel;
    self.tunnel = nil;
    self.owner = nil;
    if (!task.running) return;
    [task terminate];
    for (int i = 0; i < 100 && task.running; i++) usleep(20000);
    if (task.running) kill(task.processIdentifier, SIGKILL);
    [task waitUntilExit];
}

- (void)stopTunnel:(stringReplyBlock)reply {
    NSXPCConnection *client = NSXPCConnection.currentConnection;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.owner && self.owner != client) return reply(@"TUN 正由另一个 ClashX 实例使用。");
        [self endTunnel];
        reply(nil);
    });
}

- (void)startTunnel:(int)port reply:(stringReplyBlock)reply {
    NSXPCConnection *client = NSXPCConnection.currentConnection;
    dispatch_async(dispatch_get_main_queue(), ^{
        @synchronized (self.connections) {
            if (![self.connections containsObject:client]) return;
        }
        if (port < 1 || port > 65535) return reply(@"Clash 本地 SOCKS 端口无效。");
        if (self.owner && self.owner != client) return reply(@"另一个 ClashX 实例正在使用 TUN。");
        [self endTunnel];
        NSString *device = nil;
        for (int i = 0; i < 256; i++) {
            NSString *name = [NSString stringWithFormat:@"utun%d", i];
            if (!if_nametoindex(name.UTF8String)) { device = name; break; }
        }
        if (!device) return reply(@"没有可用的虚拟网卡。");
        NSData *data = [NSJSONSerialization dataWithJSONObject:TunnelConfig(device, port) options:0 error:nil];
        if (!data.length) return reply(@"无法生成 TUN 配置。");
        NSTask *task = [NSTask new];
        task.executableURL = [NSURL fileURLWithPath:@"/Library/PrivilegedHelperTools/com.west2online.ClashX.sing-box"];
        task.arguments = @[@"run", @"-c", @"stdin"];
        task.currentDirectoryURL = [NSURL fileURLWithPath:@"/var/empty"];
        task.environment = @{@"PATH": @"/usr/bin:/bin:/usr/sbin:/sbin", @"HOME": @"/var/empty"};
        NSPipe *input = [NSPipe pipe];
        task.standardInput = input;
        // A configuration fits in the pipe. Close it before launch to avoid
        // writing to a child that has already failed.
        [input.fileHandleForWriting writeData:data];
        [input.fileHandleForWriting closeFile];
        // A first launch may still be undergoing macOS checks after one second.
        // Wait for the pinned core's final startup signal, not just utun creation.
        NSPipe *output = [NSPipe pipe];
        task.standardError = output;
        task.standardOutput = output;
        NSError *error = nil;
        if (![task launchAndReturnError:&error]) return reply(error.localizedDescription);
        self.tunnel = task;
        self.owner = client;
        __block BOOL pending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (!pending || self.tunnel != task) return;
            pending = NO;
            [self endTunnel];
            reply(@"等待 TUN 就绪超时（15 秒）。请稍后重试。");
        });
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            // Drain the pipe throughout the session. Never retain connection logs.
            NSFileHandle *reader = output.fileHandleForReading;
            NSMutableData *startup = [NSMutableData data];
            NSData *signal = [@"sing-box started (" dataUsingEncoding:NSUTF8StringEncoding];
            for (;;) {
                @autoreleasepool {
                    NSData *chunk = reader.availableData;
                    if (!chunk.length) break;
                    if (!startup) continue;
                    [startup appendData:chunk];
                    if ([startup rangeOfData:signal options:0 range:NSMakeRange(0, startup.length)].location != NSNotFound) {
                        startup = nil;
                        dispatch_async(dispatch_get_main_queue(), ^{
                            if (!pending || self.tunnel != task) return;
                            pending = NO;
                            if (task.running && if_nametoindex(device.UTF8String)) {
                                reply(nil);
                            } else {
                                [self endTunnel];
                                reply(@"TUN 已退出或未找到虚拟网卡，请重试。");
                            }
                        });
                    } else if (startup.length > 8192) {
                        [startup replaceBytesInRange:NSMakeRange(0, startup.length - 4096) withBytes:NULL length:0];
                    }
                }
            }
            [task waitUntilExit];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.tunnel != task) return;
                self.tunnel = nil;
                self.owner = nil;
                if (!pending) {
                    [client invalidate];
                    return;
                }
                pending = NO;
                NSString *reason = task.terminationReason == NSTaskTerminationReasonExit ? @"退出码" : @"终止信号";
                reply([NSString stringWithFormat:@"TUN 进程在启动时退出（%@ %d）。请检查其他 VPN 是否正在运行。", reason, task.terminationStatus]);
            });
        });
    });
}

// MARK: - ProxyConfigRemoteProcessProtocol
- (void)getVersion:(stringReplyBlock)reply {
    NSString *version = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    if (version == nil) {
        version = @"unknown";
    }
    reply(version);
}

- (void)enableProxyWithPort:(int)port
          socksPort:(int)socksPort
            pac:(NSString *)pac
            filterInterface:(BOOL)filterInterface
                 ignoreList:(NSArray<NSString *>*)ignoreList
            error:(stringReplyBlock)reply {
    dispatch_async(dispatch_get_main_queue(), ^{
        ProxySettingTool *tool = [ProxySettingTool new];
        [tool enableProxyWithport:port socksPort:socksPort pacUrl:pac filterInterface:filterInterface ignoreList:ignoreList];
        reply(tool.settingsError);
    });
}

- (void)disableProxyWithFilterInterface:(BOOL)filterInterface reply:(stringReplyBlock)reply {
    dispatch_async(dispatch_get_main_queue(), ^{
        ProxySettingTool *tool = [ProxySettingTool new];
        [tool disableProxyWithfilterInterface:filterInterface];
        reply(tool.settingsError);
    });
}


- (void)restoreProxyWithCurrentPort:(int)port
                          socksPort:(int)socksPort
                               info:(NSDictionary *)dict
                    filterInterface:(BOOL)filterInterface
                              error:(stringReplyBlock)reply {
    dispatch_async(dispatch_get_main_queue(), ^{
        ProxySettingTool *tool = [ProxySettingTool new];
        [tool restoreProxySetting:dict currentPort:port currentSocksPort:socksPort filterInterface:filterInterface];
        reply(tool.settingsError);
    });
}

- (void)getCurrentProxySetting:(dictReplyBlock)reply {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSDictionary *info = [ProxySettingTool currentProxySettings];
        reply(info);
    });
}


@end
