#import <Foundation/Foundation.h>

// Keep policy in Clash. Only DNS transport, local networks and the upstream
// process bypass the tunnel. No DNS server or fake address pool is installed.
static NSDictionary *TunnelConfig(NSString *device, int port) {
    return @{
        @"log": @{@"level": @"error", @"disabled": @NO},
        @"inbounds": @[@{@"type": @"tun", @"interface_name": device,
            @"address": @[@"198.18.0.1/30", @"fdfe:dcba:9876::1/126"],
            @"auto_route": @YES, @"stack": @"mixed", @"mtu": @1500,
            @"sniff": @YES, @"sniff_override_destination": @YES, @"sniff_timeout": @"300ms",
            @"route_exclude_address": @[@"127.0.0.0/8", @"10.0.0.0/8", @"172.16.0.0/12",
                @"192.168.0.0/16", @"169.254.0.0/16", @"::1/128", @"fc00::/7", @"fe80::/10"]}],
        @"outbounds": @[@{@"type": @"direct", @"tag": @"direct"},
            @{@"type": @"socks", @"tag": @"clash", @"server": @"127.0.0.1",
              @"server_port": @(port), @"version": @"5"}],
        @"route": @{@"auto_detect_interface": @YES, @"rules": @[
            @{@"port": @53, @"outbound": @"direct"},
            @{@"process_name": @[@"ClashX"], @"outbound": @"direct"},
            @{@"ip_is_private": @YES, @"outbound": @"direct"}
        ], @"final": @"clash"}
    };
}
