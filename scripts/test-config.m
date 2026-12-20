#import "../ProxyConfigHelper/TunnelConfig.h"
int main(void) {
    @autoreleasepool {
        NSData *json = [NSJSONSerialization dataWithJSONObject:TunnelConfig(@"utun77", 17890) options:0 error:nil];
        if (!json.length) return 1;
        [[NSFileHandle fileHandleWithStandardOutput] writeData:json];
    }
}
