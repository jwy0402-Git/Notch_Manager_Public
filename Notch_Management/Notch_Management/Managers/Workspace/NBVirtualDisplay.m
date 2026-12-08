#import "NBVirtualDisplay.h"

// 비공개 클래스의 모양(macOS 27.0.1의 런타임에서 확인한 선택자). 클래스 심볼은 참조하지 않는다 — 이름으로 찾는다.
@interface NBPrivateVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)refreshRate;
@end

@interface NBPrivateVirtualDisplaySettings : NSObject
@property (nonatomic) unsigned int hiDPI;
@property (nonatomic, copy) NSArray *modes;
@end

@interface NBPrivateVirtualDisplayDescriptor : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) unsigned int vendorID;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic, strong) dispatch_queue_t queue;
@end

@interface NBPrivateVirtualDisplay : NSObject
@property (nonatomic, readonly) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@end

@implementation NBVirtualDisplay {
    id _display;
}

+ (BOOL)isAvailable {
    Class display = NSClassFromString(@"CGVirtualDisplay");
    return display != Nil
        && NSClassFromString(@"CGVirtualDisplayDescriptor") != Nil
        && NSClassFromString(@"CGVirtualDisplaySettings") != Nil
        && NSClassFromString(@"CGVirtualDisplayMode") != Nil
        && [display instancesRespondToSelector:@selector(initWithDescriptor:)]
        && [display instancesRespondToSelector:@selector(applySettings:)]
        && [NSClassFromString(@"CGVirtualDisplayMode") instancesRespondToSelector:@selector(initWithWidth:height:refreshRate:)];
}

+ (uint32_t)vendorID { return 0x4E42; }   // "NB"

- (nullable instancetype)initWithName:(NSString *)name
                           pixelWidth:(NSUInteger)pixelWidth
                          pixelHeight:(NSUInteger)pixelHeight
                                scale:(NSUInteger)scale
                          refreshRate:(double)refreshRate
                      sizeMillimeters:(CGSize)sizeMillimeters
                               serial:(uint32_t)serial {
    self = [super init];
    if (!self || !NBVirtualDisplay.isAvailable || pixelWidth == 0 || pixelHeight == 0) { return nil; }
    @try {
        NBPrivateVirtualDisplayDescriptor *descriptor = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
        descriptor.name = name;
        descriptor.maxPixelsWide = (unsigned int)pixelWidth;
        descriptor.maxPixelsHigh = (unsigned int)pixelHeight;
        descriptor.sizeInMillimeters = sizeMillimeters;
        descriptor.vendorID = NBVirtualDisplay.vendorID;
        descriptor.productID = 0x0140;   // v0.1.4
        // 같은 번호의 디스플레이는 시스템이 배치(어느 쪽에 붙였는지)를 기억한다 — 기기마다 같은 값을 준다.
        descriptor.serialNum = serial;
        descriptor.queue = dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0);
        id display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
        if (!display) { return nil; }
        NBPrivateVirtualDisplaySettings *settings = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
        NSUInteger divisor = scale >= 2 ? 2 : 1;
        settings.hiDPI = divisor == 2 ? 1 : 0;
        // 모드는 점 크기로 준다(HiDPI면 화면 버퍼는 그 두 배 = 요청한 픽셀).
        id mode = [[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:pixelWidth / divisor height:pixelHeight / divisor refreshRate:refreshRate];
        if (!mode) { return nil; }
        settings.modes = @[mode];
        if (![(NBPrivateVirtualDisplay *)display applySettings:settings]) { return nil; }
        if ([(NBPrivateVirtualDisplay *)display displayID] == 0) { return nil; }
        _display = display;
    } @catch (NSException *exception) {
        NSLog(@"[Workspace] virtual display not created: %@", exception.reason);
        return nil;
    }
    return self;
}

- (CGDirectDisplayID)displayID {
    return _display ? [(NBPrivateVirtualDisplay *)_display displayID] : 0;
}

- (void)invalidate {
    _display = nil;
}

@end
