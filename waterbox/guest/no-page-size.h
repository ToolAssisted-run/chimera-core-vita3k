/* Forced into psvpfsparser's guest build (CMakeLists.txt). musl's <limits.h>
 * defines PAGE_SIZE as a macro, and PfsSaveData.cpp names a constant of its
 * own PAGE_SIZE: the header is read here first, then the macro is dropped.
 * <limits.h> is guarded, so no later include defines it again. */
#include <limits.h>
#undef PAGE_SIZE
