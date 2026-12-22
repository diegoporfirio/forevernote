{{flutter_js}}
{{flutter_build_config}}
// ForeverNote custom bootstrap.
//
// - Never registers a Flutter service worker: the deprecated worker
//   force-navigates every client when it activates, which reloads the page in
//   a loop when an older worker is still installed in the browser.
// - Appends the build version (from version.json) to main.dart.js so a newly
//   deployed build is never shadowed by a stale copy cached by the browser or
//   by an older service worker. Without this, a new index.html could run an
//   old main.dart.js whose restore path still deadlocks.
(function () {
  var flutter = window._flutter;
  var loader = flutter && flutter.loader;
  if (!loader) {
    return;
  }
  function start() {
    loader.load();
  }
  function versionEntrypoint(version) {
    var config = flutter.buildConfig;
    if (!config || !config.builds || !version) {
      return;
    }
    for (var index = 0; index < config.builds.length; index++) {
      var build = config.builds[index];
      if (build && build.mainJsPath && build.mainJsPath.indexOf('?') < 0) {
        build.mainJsPath = build.mainJsPath + '?v=' + version;
      }
    }
  }
  if (typeof fetch !== 'function') {
    start();
    return;
  }
  fetch('version.json', { cache: 'no-store' })
    .then(function (response) {
      if (!response.ok) {
        throw new Error('version.json unavailable');
      }
      return response.json();
    })
    .then(function (info) {
      if (info && info.version) {
        var version = String(info.version);
        if (info.build_number) {
          version += '+' + String(info.build_number);
        }
        versionEntrypoint(encodeURIComponent(version));
      }
    })
    .catch(function () {})
    .then(start, start);
})();
