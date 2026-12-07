#include "CmuxTerminalLocaleC.h"

#include <locale.h>
#include <string.h>
#include <xlocale.h>

bool cmux_terminal_locale_matches_environment(void) {
    locale_t candidate = newlocale(LC_ALL_MASK, "", NULL);
    if (candidate == NULL) {
        return false;
    }

    const struct { int category; int mask; } categories[] = {
        { LC_COLLATE, LC_COLLATE_MASK },
        { LC_CTYPE, LC_CTYPE_MASK },
        { LC_MESSAGES, LC_MESSAGES_MASK },
        { LC_MONETARY, LC_MONETARY_MASK },
        { LC_NUMERIC, LC_NUMERIC_MASK },
        { LC_TIME, LC_TIME_MASK }
    };
    bool matches = true;
    for (size_t i = 0; i < sizeof(categories) / sizeof(categories[0]); ++i) {
        const char *current = setlocale(categories[i].category, NULL);
        const char *expected = querylocale(categories[i].mask, candidate);
        if (current == NULL || expected == NULL || strcmp(current, expected) != 0) {
            matches = false;
            break;
        }
    }
    freelocale(candidate);
    return matches;
}
