import 'package:flutter/foundation.dart';

import '../../core/platform_support.dart';
import 'google_auth_base.dart';
import 'google_auth_desktop_stub.dart'
    if (dart.library.io) 'google_auth_desktop_io.dart'
    as desktop;
import 'google_auth_sign_in.dart';

export 'google_auth_base.dart';

GoogleAuthService createGoogleAuthService() {
  if (!kIsWeb && isWindowsDesktop) {
    final desktopService = desktop.createDesktopGoogleAuthService();
    if (desktopService != null) {
      return desktopService;
    }
  }
  return GoogleSignInAuthService();
}
