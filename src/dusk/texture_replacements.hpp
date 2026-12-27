#pragma once

#include <cstdint>

namespace dusk::texture_replacements {

// Mod replacements are prioritized *over* user replacements (<data folder>/texture_replacements/)
inline constexpr int32_t kUserTextureReplacementPriority = -1'000'000;

void reload();
void shutdown();

// Number of user texture replacement registrations from the last reload() (0 when disabled).
size_t registration_count();
// False when game.enableTextureReplacements is off, so reload() registers nothing.
bool enabled_in_settings();

}
