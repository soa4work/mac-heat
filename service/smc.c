// Read-only AppleSMC user client. Calls are serialized by the caller.
#include <CoreFoundation/CFByteOrder.h>
#include <IOKit/IOKitLib.h>
#include <stdint.h>
#include <string.h>

typedef struct {
    uint32_t key;
    uint8_t version[6];
    uint16_t limitsVersion, limitsLength;
    uint32_t limits[3];
    struct { uint32_t size, type; uint8_t attributes; } info;
    uint8_t result, status, command;
    uint32_t index;
    uint8_t bytes[32];
} Packet;
_Static_assert(sizeof(Packet) == 80, "SMC ABI");
static io_connect_t connection;
static int request(uint8_t command, uint32_t key, uint32_t index, uint32_t size, Packet *out) {
    Packet in = {.command = command, .key = key, .index = index, .info.size = size};
    size_t length = sizeof(*out);
    return IOConnectCallStructMethod(connection, 2, &in, sizeof(in), out, &length) == KERN_SUCCESS
        && length == sizeof(*out) && out->result == 0;
}
void smcTemperatures(int32_t values[3]) {
    static uint32_t keys[512];
    static unsigned count;
    if (!connection) {
        io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
        if (!service) return;
        kern_return_t status = IOServiceOpen(service, mach_task_self(), 0, &connection);
        IOObjectRelease(service);
        if (status != KERN_SUCCESS) return;
    }
    Packet out;
    if (!count) {
        if (!request(5, '#KEY', 0, 4, &out)) return;
        uint32_t total;
        memcpy(&total, out.bytes, 4);
        total = CFSwapInt32BigToHost(total);
        for (unsigned i = 0; i < total && i < 65536 && count < 512; i++) {
            if (!request(8, 0, i, 0, &out)) continue;
            uint32_t k = out.key, prefix = k >> 16;
            if (prefix != 'Tp' && prefix != 'Tf' && prefix != 'Te' && prefix != 'Tg') continue;
            if (request(9, k, 0, 0, &out) && out.info.type == 'flt ' && out.info.size == 4)
                keys[count++] = k;
        }
    }
    for (unsigned i = 0; i < count; i++) {
        if (!request(5, keys[i], 0, 4, &out)) continue;
        float t;
        memcpy(&t, out.bytes, 4);
        unsigned group = keys[i] >> 16;
        int slot = group == 'Te' ? 1 : group == 'Tg' ? 2 : 0;
        if (t > 0 && t < 150 && t > values[slot]) values[slot] = (int)t;
    }
}
