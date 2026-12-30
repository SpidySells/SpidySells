// Interactive map for choosing a delivery point. Loaded only when a customer opens it.
// Map tiles come from OpenFreeMap: free for business use, no key. Attribution is shown by the map.
import maplibregl from 'maplibre-gl';
import 'maplibre-gl/dist/maplibre-gl.css';

const startView = { center: [88.34, 22.58], zoom: 10.5 };

export function createPinMap(container, { onPick, onError }) {
  const map = new maplibregl.Map({
    container,
    style: 'https://tiles.openfreemap.org/styles/liberty',
    ...startView,
    cooperativeGestures: false,
    dragRotate: false,
    pitchWithRotate: false,
    attributionControl: { compact: true }
  });
  map.scrollZoom.disable();
  map.touchZoomRotate.disableRotation();
  map.addControl(new maplibregl.NavigationControl({ showCompass: false }), 'top-right');
  let marker = null;
  let styleReady = false;
  map.once('styledata', () => { styleReady = true; });
  map.on('error', event => { if (!styleReady) onError(event.error); });
  const pick = ({ lat, lng }) => onPick({ lat, lon: lng });
  map.on('click', event => pick(event.lngLat));
  return {
    show(point, recenter) {
      if (!point) { marker?.remove(); marker = null; return; }
      if (!marker) {
        marker = new maplibregl.Marker({ color: '#df1b38', scale: 1.25, draggable: true }).setLngLat([point.lon, point.lat]).addTo(map);
        marker.on('dragend', () => pick(marker.getLngLat()));
      } else marker.setLngLat([point.lon, point.lat]);
      if (recenter) map.jumpTo({ center: [point.lon, point.lat], zoom: Math.max(map.getZoom(), 16) });
    },
    destroy() { map.remove(); }
  };
}
