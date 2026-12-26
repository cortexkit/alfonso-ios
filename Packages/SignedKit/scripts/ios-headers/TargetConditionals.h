// The only header of Apple's that ring asks for when it's compiled without a C library. The compiler can't be given
// Apple's own on Linux. These are its two facts that ring reads, for an iPhone and its simulator alike.
#define TARGET_OS_MAC 1
#define TARGET_OS_OSX 0
#define TARGET_OS_IPHONE 1
