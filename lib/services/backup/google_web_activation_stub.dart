typedef GoogleWebActivationCallback = void Function();
typedef GoogleWebActivationStopper = void Function();

/// Native platforms have no browser user-activation listener to attach.
GoogleWebActivationStopper listenForGoogleWebActivation(
  GoogleWebActivationCallback onActivation,
) {
  return () {};
}
