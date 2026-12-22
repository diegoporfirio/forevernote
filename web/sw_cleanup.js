// ForeverNote does not use a service worker for its own assets, but older
// Flutter web builds registered one. The deprecated Flutter service-worker
// shim unregisters itself on activation and force-navigates every client;
// when the hosting layer serves changing worker bytes that becomes a
// reload loop on every page load. Drop any root-scope registration left
// by older builds and hide getRegistration() from the Flutter bootstrap
// (which would otherwise re-register/update the worker and reload again).
// Registrations under sub-paths (for example the notifications worker)
// are left untouched.
(function () {
  if (!('serviceWorker' in navigator)) {
    return;
  }
  var rootScope;
  try {
    rootScope = new URL('./', window.location.href).href;
  } catch (e) {
    return;
  }
  var getRegistrations = navigator.serviceWorker.getRegistrations.bind(
    navigator.serviceWorker,
  );
  getRegistrations()
    .then(function (registrations) {
      registrations.forEach(function (registration) {
        if (registration.scope === rootScope) {
          registration.unregister();
        }
      });
    })
    .catch(function () {});
  navigator.serviceWorker.getRegistration = function () {
    return Promise.resolve(undefined);
  };
  // Drop the old Flutter service worker caches too; the app serves its own
  // assets and does not read Cache Storage.
  if (typeof caches !== 'undefined' && caches.keys) {
    caches
      .keys()
      .then(function (keys) {
        keys.forEach(function (key) {
          caches.delete(key);
        });
      })
      .catch(function () {});
  }
})();
