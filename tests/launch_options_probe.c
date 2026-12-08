// The rule that decides whether a launch option line needs a shell.
#include "../src/feats/launch_options_match.h"

#include <stdio.h>
#include <string.h>

static int failures;

static void check(const char *cmd, int want, const char *what) {
    int got = sx_launch_options_need_shell(cmd);
    if (got != want) {
        printf("FAIL %s: expected %d, got %d\n", what, want, got);
        failures++;
    } else {
        printf("  ok    %s -> %d\n", what, got);
    }
}

int main(void) {
    const char *game = "'/x/compatibilitytools.d/notproton-26.3/.'/run waitforexitandrun '/g/a.exe'";
    char line[512];

    printf("== a NAME=value line is handed to the shell ==\n");
    snprintf(line, sizeof line, "WINEMSYNC=1 CX_GRAPHICS_BACKEND=d3dmetal %s", game);
    check(line, 1, "two assignments");
    snprintf(line, sizeof line, "CX_GRAPHICS_BACKEND=dxmt %s", game);
    check(line, 1, "one assignment");
    check("DXVK_HUD=0", 1, "assignment only");
    check("  A=1", 1, "leading spaces");

    printf("== anything else is left exactly as it was ==\n");
    check(game, 0, "a plain tool command");
    check("'/x/run' waitforexitandrun '/g/a.exe' res://scenes/menu.tscn", 0, "a tool command with arguments");
    check("", 0, "an empty line");
    check(NULL, 0, "no line at all");
    check("1WINEMSYNC=1", 0, "a name that starts with a digit");
    check("-fullscreen", 0, "a flag first");
    check("C:\\games\\A.exe", 0, "a windows path");
    check("A-B=1", 0, "a name with a dash");
    check("A B=1", 0, "a name with a space");
    check("note=aw=r", 1, "a value containing =");

    if (failures) {
        printf("\n%d assertion(s) failed\n", failures);
        return 1;
    }
    printf("\n==> launch-options: all assertions hold\n");
    return 0;
}
