// win_keys.h - The shortcut that calls the app from anywhere, and whether somebody is at the computer. Everything here
// runs on the UI thread of win_ui.cpp.
#pragma once

#include <string>

namespace keys {

void start();
void stop();
// The shortcut as the bar shows it.
const std::wstring& name();
// The ordinary hot key in force, for the hooks of any thread: its MOD_* in the high word and its key in the low one; 0 with none.
unsigned int shortcut();

} // namespace keys
