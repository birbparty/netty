/* Single translation unit for the vendored psvDebugScreen unit.
 *
 * debugScreen.h is header-only style: it #includes debugScreen.c, which in turn
 * #includes debugScreenFont.c. Pulling it in via exactly ONE compiled .c (this
 * shim) forces the implementation into a single TU. The Nim side declares the
 * psvDebugScreen* procs as bare {.importc.} with no header, so Nim emits no
 * include and does not duplicate the impl — symbols resolve at link against this
 * TU. See examples/client_vita.nim and .agents/plans/vita-support/06. */
/* This VitaSDK debugScreen only pulls its implementation when the includer asks
 * for it: debugScreen.h #includes debugScreen.c ONLY under DEBUG_SCREEN_CODE_INCLUDE
 * (newer header; older ones included it unconditionally). So include the .c
 * directly here — it pulls debugScreen.h (prototypes) and debugScreenFont.c itself,
 * compiling the whole unit into this one TU. <stdint.h> first because the headers
 * use uint32_t without including it themselves. */
#include <stdint.h>
#include "debugScreen.c"
