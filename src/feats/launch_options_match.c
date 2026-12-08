// Kept free of Steam, Dobby and logging, so the rule can be tested on its own.
#include "launch_options_match.h"

int sx_launch_options_need_shell(const char *cmd) {
    if (!cmd) return 0;
    const char *p = cmd;
    while (*p == ' ' || *p == '\t') p++;
    if (!((*p >= 'A' && *p <= 'Z') || (*p >= 'a' && *p <= 'z') || *p == '_')) return 0;
    for (; *p; p++) {
        if (*p == '=') return 1;
        int name_char = (*p >= 'A' && *p <= 'Z') || (*p >= 'a' && *p <= 'z')
                     || (*p >= '0' && *p <= '9') || *p == '_';
        if (!name_char) return 0;
    }
    return 0;
}
