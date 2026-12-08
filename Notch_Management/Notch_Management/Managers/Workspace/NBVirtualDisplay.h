#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 가상 디스플레이 하나(v0.1.4 B1) — Galaxy Tab이 보여 줄 확장 모니터.
///
/// macOS에는 추가 디스플레이를 만드는 공개 API가 없다. CoreGraphics의 `CGVirtualDisplay`(헤더 없는 비공개 클래스)만이
/// 시스템이 진짜 모니터로 다루는 화면을 만든다(macOS 27.0.1에서 확인). 그래서:
///   · 클래스를 이름으로 찾는다 — 다음 macOS에서 사라져도 앱은 그대로 뜨고 이 기능만 "쓸 수 없음"이 된다.
///   · 이 파일 밖에서는 비공개 API를 만지지 않는다. 복원·디스플레이 매핑·스냅샷 코드(RestoreEngine·DisplayMapper·SnapshotManager)는 이 클래스를 모른다.
///   · Personal Automation Edition 기능이다(프로젝트 규칙: Public Edition은 비공개 API를 쓰지 않는다).
/// 객체가 사라지면 디스플레이도 사라진다 — 창은 시스템이 남은 화면으로 옮긴다.
@interface NBVirtualDisplay : NSObject

/// 이 macOS에서 가상 디스플레이를 만들 수 있는가.
@property (class, readonly) BOOL isAvailable;

/// NotchBridge가 만든 가상 디스플레이의 제조사 번호 — 다른 코드가 "실제 모니터가 아니다"를 알아볼 때 쓴다.
@property (class, readonly) uint32_t vendorID;

/// 픽셀 크기와 배율(2면 HiDPI — 점 크기는 절반). 만들지 못하면 nil.
- (nullable instancetype)initWithName:(NSString *)name
                           pixelWidth:(NSUInteger)pixelWidth
                          pixelHeight:(NSUInteger)pixelHeight
                                scale:(NSUInteger)scale
                          refreshRate:(double)refreshRate
                      sizeMillimeters:(CGSize)sizeMillimeters
                               serial:(uint32_t)serial;

@property (readonly) CGDirectDisplayID displayID;

/// 디스플레이를 없앤다(이후 `displayID`는 0).
- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
