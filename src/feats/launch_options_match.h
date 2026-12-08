// Which launch option lines Steam cannot run by itself.
#ifndef MACSTEAM_FEATS_LAUNCH_OPTIONS_MATCH_H
#define MACSTEAM_FEATS_LAUNCH_OPTIONS_MATCH_H

// True when the line begins with NAME=value, the one shape Steam's macOS client
// reads as a program path rather than an environment variable.
int sx_launch_options_need_shell(const char *cmd);

#endif
