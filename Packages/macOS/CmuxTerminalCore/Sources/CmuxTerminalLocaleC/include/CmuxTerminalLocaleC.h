#ifndef CMUX_TERMINAL_LOCALE_C_H
#define CMUX_TERMINAL_LOCALE_C_H

#include <stdbool.h>

/// Compares the process locale against a separate locale resolved from
/// the current environment. Never changes the process or thread locale.
bool cmux_terminal_locale_matches_environment(void);

#endif
