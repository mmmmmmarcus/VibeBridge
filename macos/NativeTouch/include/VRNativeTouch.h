#ifndef VR_NATIVE_TOUCH_H
#define VR_NATIVE_TOUCH_H
#include <stdint.h>
#include <CoreFoundation/CoreFoundation.h>
// Main-thread, read-only source lookup for an existing CoreGraphics media event.
uint64_t vr_media_event_sender(CFTypeRef event);
#endif
