import 'package:flutter/material.dart';

import '../models/channel_layout_model.dart';

/// The icon of a server app, shared by the channel sidebar and Server Admin.
IconData serverAppIcon(String appId) => switch (appId) {
  ServerAppIds.calendar => Icons.calendar_month_rounded,
  ServerAppIds.files => Icons.folder_shared_rounded,
  ServerAppIds.dj => Icons.album_rounded,
  ServerAppIds.voices => Icons.record_voice_over_rounded,
  ServerAppIds.agents => Icons.smart_toy_rounded,
<<<<<<< HEAD
  ServerAppIds.watch => Icons.live_tv_rounded,
=======
>>>>>>> 32b5ba0037e740b4825439ef129bcb121a23a18c
  _ => Icons.apps_rounded,
};
