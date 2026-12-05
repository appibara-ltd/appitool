// Builds the whole HarfBuzz library from its single-file amalgamation (src/harfbuzz.cc).
// Platform integrations (FreeType, CoreText, ICU, glib, ...) stay off: they are only
// compiled when their HAVE_* macro is defined, and none is.
#include "src/harfbuzz.cc"
