// Generated from maplibre-style-spec src/reference/v8.json: the layout and paint properties MapLibre
// knows for each layer type. mapbox_style.dart drops any other property from a Mapbox style, because
// maplibre-gl-js (the web app) refuses a whole style over one property it does not know.
// From maplibre-style-spec 0bc7e9b (2026-12-19): regenerate from that file if MapLibre adds properties.

/// layer type → the layout and paint properties MapLibre accepts for it
const maplibreLayerProperties = <String, Set<String>>{
  'fill': {
    'fill-sort-key', 'visibility', 'fill-antialias', 'fill-opacity', 'fill-layer-opacity', 'fill-layer-blend',
    'fill-color', 'fill-outline-color', 'fill-translate', 'fill-translate-anchor', 'fill-pattern',
    'fill-rounded-corner-distance',
  },
  'line': {
    'line-cap', 'line-join', 'line-miter-limit', 'line-round-limit', 'line-sort-key', 'visibility',
    'line-opacity', 'line-layer-opacity', 'line-layer-blend', 'line-color', 'line-translate',
    'line-translate-anchor', 'line-width', 'line-gap-width', 'line-offset', 'line-blur', 'line-dasharray',
    'line-pattern', 'line-gradient',
  },
  'symbol': {
    'symbol-placement', 'symbol-spacing', 'symbol-avoid-edges', 'symbol-sort-key', 'symbol-z-order',
    'icon-allow-overlap', 'icon-overlap', 'icon-ignore-placement', 'icon-optional', 'icon-rotation-alignment',
    'icon-size', 'icon-text-fit', 'icon-text-fit-padding', 'icon-image', 'icon-rotate', 'icon-padding',
    'icon-keep-upright', 'icon-offset', 'icon-anchor', 'icon-pitch-alignment', 'text-pitch-alignment',
    'text-rotation-alignment', 'text-field', 'text-font', 'text-size', 'text-max-width', 'text-line-height',
    'text-letter-spacing', 'text-justify', 'text-radial-offset', 'text-variable-anchor',
    'text-variable-anchor-offset', 'text-anchor', 'text-max-angle', 'text-writing-mode', 'text-rotate',
    'text-padding', 'text-keep-upright', 'text-transform', 'text-offset', 'text-allow-overlap',
    'text-overlap', 'text-ignore-placement', 'text-optional', 'symbol-height-offset', 'symbol-height-anchor',
    'visibility', 'icon-opacity', 'icon-color', 'icon-halo-color', 'icon-halo-width', 'icon-halo-blur',
    'icon-translate', 'icon-translate-anchor', 'text-opacity', 'text-color', 'text-halo-color',
    'text-halo-width', 'text-halo-blur', 'text-translate', 'text-translate-anchor',
  },
  'circle': {
    'circle-sort-key', 'visibility', 'circle-radius', 'circle-color', 'circle-blur', 'circle-opacity',
    'circle-translate', 'circle-translate-anchor', 'circle-pitch-scale', 'circle-pitch-alignment',
    'circle-stroke-width', 'circle-stroke-color', 'circle-stroke-opacity',
  },
  'heatmap': {
    'heatmap-geometry-mode', 'visibility', 'heatmap-radius', 'heatmap-weight', 'heatmap-intensity',
    'heatmap-color', 'heatmap-opacity',
  },
  'fill-extrusion': {
    'visibility', 'fill-extrusion-rounded-corner-distance', 'fill-extrusion-roof-shape',
    'fill-extrusion-roof-direction', 'fill-extrusion-opacity', 'fill-extrusion-color',
    'fill-extrusion-roof-color', 'fill-extrusion-roof-height', 'fill-extrusion-translate',
    'fill-extrusion-translate-anchor', 'fill-extrusion-pattern', 'fill-extrusion-height',
    'fill-extrusion-base', 'fill-extrusion-vertical-gradient',
    'fill-extrusion-ambient-occlusion-wall-intensity', 'fill-extrusion-ambient-occlusion-wall-radius',
    'fill-extrusion-ambient-occlusion-ground-intensity', 'fill-extrusion-ambient-occlusion-ground-radius',
  },
  'raster': {
    'visibility', 'raster-opacity', 'raster-layer-blend', 'raster-hue-rotate', 'raster-brightness-min',
    'raster-brightness-max', 'raster-saturation', 'raster-contrast', 'resampling', 'raster-resampling',
    'raster-fade-duration',
  },
  'hillshade': {
    'visibility', 'hillshade-illumination-direction', 'hillshade-illumination-altitude',
    'hillshade-illumination-anchor', 'hillshade-exaggeration', 'hillshade-shadow-color',
    'hillshade-highlight-color', 'hillshade-accent-color', 'hillshade-method', 'resampling',
  },
  'color-relief': {
    'visibility', 'color-relief-opacity', 'color-relief-color', 'resampling',
  },
  'background': {
    'visibility', 'background-color', 'background-pattern', 'background-opacity',
  },
};
