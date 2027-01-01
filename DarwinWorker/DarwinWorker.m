// Adapted from Swipterm's DarwinWorker/DarwinWorker.m, Copyright (C) 2026 nekohasekai, GPLv3 or later.
// Changed for EXCode on 2026-12-29. See ThirdParty/SwiptermKit/NOTICE.md.

#import <Foundation/Foundation.h>
#import <LibSwiptermDarwinWorker/darwin_worker.h>
#import <xpc/xpc.h>

// EXCode/Engine/ExtensionLauncher.swift declares both as well.
@protocol DarwinWorkerService
- (void)runWithMessage:(xpc_object_t)message;
- (void)accessFolder:(NSURL *)folder token:(NSString *)token bookmark:(NSData *)bookmark;
@end

// Of libsystem_sandbox.
extern int64_t sandbox_extension_consume(const char *token);

static BOOL canList(NSURL *folder) {
    return [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder.path error:NULL] != nil;
}

@protocol DarwinWorkerHost
- (void)workerDidStart;
@end

@interface NSExtensionContext (DarwinWorker)
- (NSXPCConnection *)_auxiliaryConnection;
- (instancetype)initWithInputItems:(NSArray *)items
                  listenerEndpoint:(NSXPCListenerEndpoint *)endpoint
                       contextUUID:(NSUUID *)uuid;
@end

@interface DarwinWorkerContext : NSExtensionContext
@property(nonatomic, readonly) NSXPCListenerEndpoint *endpoint;
@end

@implementation DarwinWorkerContext

- (instancetype)initWithInputItems:(NSArray *)items
                  listenerEndpoint:(NSXPCListenerEndpoint *)endpoint
                       contextUUID:(NSUUID *)uuid {
    if ((self = [super initWithInputItems:items listenerEndpoint:nil contextUUID:uuid])) {
        _endpoint = endpoint;
    }
    return self;
}

@end

@interface DarwinWorker : NSObject <NSExtensionRequestHandling, DarwinWorkerService>
@property(nonatomic) NSXPCConnection *connection;
@end

@implementation DarwinWorker

- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {
    self.connection = context._auxiliaryConnection;
    if (!self.connection && [context isKindOfClass:DarwinWorkerContext.class]) {
        NSXPCListenerEndpoint *endpoint = ((DarwinWorkerContext *)context).endpoint;
        self.connection = endpoint ? [[NSXPCConnection alloc] initWithListenerEndpoint:endpoint] : nil;
    }
    if (!self.connection) {
        NSLog(@"DarwinWorker: no XPC connection from %@._auxiliaryConnection or the extension listener endpoint", NSStringFromClass(context.class));
        _exit(1);
    }
    NSXPCInterface *interface = [NSXPCInterface interfaceWithProtocol:@protocol(DarwinWorkerService)];
    [interface setXPCType:XPC_TYPE_DICTIONARY
              forSelector:@selector(runWithMessage:)
            argumentIndex:0
                  ofReply:NO];
    self.connection.exportedInterface = interface;
    self.connection.exportedObject = self;
    self.connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(DarwinWorkerHost)];
    self.connection.invalidationHandler = ^{
        _exit(0);
    };
    [self.connection resume];
    [self.connection.remoteObjectProxy workerDidStart];
}

// A folder of EXCode's that macOS is to use. Access lasts until this process ends. iOS has more than one way to
// pass it on, so this tries each until the folder opens.
- (void)accessFolder:(NSURL *)folder token:(NSString *)token bookmark:(NSData *)bookmark {
    [folder startAccessingSecurityScopedResource];
    if (canList(folder)) return;
    if (token) sandbox_extension_consume(token.UTF8String);
    if (canList(folder)) return;
    NSURL *resolved = bookmark ? [NSURL URLByResolvingBookmarkData:bookmark options:0 relativeToURL:nil
                                               bookmarkDataIsStale:NULL error:NULL] : nil;
    [resolved startAccessingSecurityScopedResource];
    if (!canList(folder)) NSLog(@"DarwinWorker: no access to %@", folder.lastPathComponent);
}

- (void)runWithMessage:(xpc_object_t)message {
    mach_port_t bootstrap = xpc_dictionary_copy_mach_send(message, "bootstrap");
    // Unlike a block of the main queue, one of the run loop leaves the queue to the programs that run in it.
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopDefaultMode, ^{
        darwin_worker_run(bootstrap);
    });
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

@end
