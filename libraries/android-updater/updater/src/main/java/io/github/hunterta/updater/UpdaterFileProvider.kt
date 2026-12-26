package io.github.hunterta.updater

import androidx.core.content.FileProvider

/**
 * Dedicated FileProvider subclass so apps using their own FileProvider never collide on manifest merge.
 */
class UpdaterFileProvider : FileProvider()
