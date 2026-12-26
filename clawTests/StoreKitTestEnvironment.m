#import <Foundation/Foundation.h>
#import <StoreKitTest/StoreKitTest.h>

@interface ClawStoreKitTestEnvironment : NSObject
@end

@implementation ClawStoreKitTestEnvironment

+ (void)load {
    @autoreleasepool {
        // Hosted tests load before the app creates StoreKitModel.pro. Configure
        // local StoreKit now so its first connection cannot cache Sandbox mode.
        NSURL *configuration = [[NSBundle bundleForClass:self] URLForResource:@"pro"
                                                              withExtension:@"storekit"
                                                               subdirectory:@"Fixtures"];
        if (!configuration) {
            NSLog(@"Local StoreKit fixture is missing from the unit-test bundle");
            return;
        }
        NSError *error = nil;
        static SKTestSession *session;
        session = [[SKTestSession alloc] initWithContentsOfURL:configuration error:&error];
        session.disableDialogs = YES;
        if (error) {
            NSLog(@"Unable to configure local StoreKit before app launch: %@", error);
        }
    }
}

@end
