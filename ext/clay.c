/* The single translation unit that turns header-only Clay into an object
 * file. Clay ships as one `clay.h` (ADR-0001 item 9): every consumer must
 * compile exactly one `.c` with `CLAY_IMPLEMENTATION` defined, and include
 * the header without it everywhere else. This is that one file, and it has
 * no business growing anything else -- a second definition here would be a
 * duplicate symbol, and any Clay-adjacent C we later want belongs in its
 * own file that `#include "clay.h"` plainly.
 *
 * Nothing is configured. Clay's tunables (CLAY_MAX_ELEMENT_COUNT and
 * friends) are `#ifndef`-guarded defaults, and overriding one here would
 * silently change Clay_MinMemorySize() -- which the spec suite pins at
 * 6133248 for the defaults on x86_64-linux. Change a tunable and that
 * number moves; the assertion is the thing that would tell you.
 */
#define CLAY_IMPLEMENTATION
#include "clay.h"
