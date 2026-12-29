{{flutter_js}}
{{flutter_build_config}}

// Adding ?draw=cpu to the address draws the app without the phone's graphics
// chip. It is slower. Use it to check whether a garbled screen comes from the
// chip or from the app.
const drawOnCpu =
  new URLSearchParams(window.location.search).get('draw') === 'cpu';

_flutter.loader.load({
  config: drawOnCpu ? { canvasKitForceCpuOnly: true } : {},
});
