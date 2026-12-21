package com.bostrot.weft

import androidx.core.content.FileProvider

/// Serves the thumbnails a photo notification shows to Android's notification
/// service, which draws a `MessagingStyle` picture from a `content://` URI.
///
/// Not exported: posting the notification grants the system read access to
/// the URI it names, and no other app can open it. Its own subclass, so the
/// manifest entry never collides with a plugin's `FileProvider`. The paths are
/// in `res/xml/notification_image_paths.xml`; the authority is fixed because
/// `notification_images.dart` names it.
class NotificationImageProvider : FileProvider()
