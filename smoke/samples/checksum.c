/* Sample target for the smoke test: a tiny program we own and compile here. */

__attribute__((noinline))
unsigned int lente_sample_checksum(const unsigned char *data, unsigned long length) {
    unsigned int acc = 0;
    for (unsigned long i = 0; i < length; i++) {
        acc = acc * 31u + data[i];
    }
    return acc;
}

int main(void) {
    static const unsigned char message[] = { 'L', 'E', 'N', 'T', 'E' };
    return (int)(lente_sample_checksum(message, sizeof message) & 0x7Fu);
}
