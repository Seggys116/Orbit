// Run via `simctl spawn`: posts Device Hub's HID event to fold or rotate the iPhone Duo, which simctl cannot do itself.

#import <Foundation/Foundation.h>

#include <mach/mach_time.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;

extern IOHIDEventRef IOHIDEventCreateVendorDefinedEvent(CFAllocatorRef allocator, uint64_t timeStamp,
    uint32_t usagePage, uint32_t usage, uint32_t version, const uint8_t *data, CFIndex length, uint32_t options);
extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreateWithType(CFAllocatorRef allocator, int type,
    CFDictionaryRef properties);
extern void IOHIDEventSystemClientDispatchEvent(IOHIDEventSystemClientRef client, IOHIDEventRef event);
extern CFDataRef IOCFSerialize(CFTypeRef object, CFOptionFlags options);

enum {
    kUsagePage = 0xFF61,
    kUsage = 0x5B,
    kClientTypeSimple = 4,
    kSerializeBinary = 1,
};

static void send_payload(IOHIDEventSystemClientRef client, CFStringRef source, CFStringRef type, CFTypeRef value) {
    const void *keys[] = {CFSTR("provider"), CFSTR("source"), CFSTR("type"), CFSTR("value")};
    const void *values[] = {CFSTR("com.apple.Virtualization.VirtualMachines"), source, type, value};
    CFDictionaryRef payload = CFDictionaryCreate(NULL, keys, values, 4,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDataRef data = IOCFSerialize(payload, kSerializeBinary);
    if (data) {
        IOHIDEventRef event = IOHIDEventCreateVendorDefinedEvent(NULL, mach_absolute_time(), kUsagePage, kUsage, 0,
            CFDataGetBytePtr(data), CFDataGetLength(data), 0);
        if (event) {
            IOHIDEventSystemClientDispatchEvent(client, event);
            CFRelease(event);
        }
        CFRelease(data);
    }
    CFRelease(payload);
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: duo_pose angle <degrees> | duo_pose orient <orientation>\n");
        return 64;
    }
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreateWithType(NULL, kClientTypeSimple, NULL);
    if (!client) {
        fprintf(stderr, "duo_pose: failed to create a HID event system client\n");
        return 1;
    }
    if (strcmp(argv[1], "angle") == 0) {
        double degrees = fmin(fmax(atof(argv[2]), 0), 180);
        CFNumberRef value = CFNumberCreate(NULL, kCFNumberDoubleType, &degrees);
        send_payload(client, CFSTR("hinge-slider-control"), CFSTR("range"), value);
        CFRelease(value);
    } else if (strcmp(argv[1], "orient") == 0) {
        CFStringRef value = CFStringCreateWithCString(NULL, argv[2], kCFStringEncodingUTF8);
        send_payload(client, CFSTR("orientation-picker-control"), CFSTR("enum"), value);
        CFRelease(value);
    } else {
        fprintf(stderr, "duo_pose: unknown command %s\n", argv[1]);
        return 64;
    }
    usleep(20000);
    return 0;
}
