export function object(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value) ? value : null;
}
export function text(value) {
  return typeof value === 'string' || typeof value === 'number' ? String(value) : 'Нет данных';
}
export function assertReply(value) {
  const row = object(value);
  const statuses = row?.status;
  if ((Array.isArray(statuses) && statuses.some(s => s?.status === 'error')) ||
      object(statuses)?.status === 'error') throw new Error('RCI_DEVICE_ERROR');
  if (!row) throw new Error('RCI_FORMAT');
  return row;
}
export function versionInfo(reply) {
  const row = assertReply(reply);
  // Deliberately exclude serial, service tag, MAC, hostname and raw response.
  return {model: text(row.model), firmware: text(row.title ?? row.release)};
}
export function tunnelInfo(reply) {
  const row = assertReply(reply);
  const source = row.interface ?? row;
  let iface;
  if (Array.isArray(source)) {
    iface = source.find(x => x?.id === 'OpkgTun0' || x?.name === 'OpkgTun0');
  } else if (object(source)) {
    iface = source.OpkgTun0;
    if (!iface && (source.id === 'OpkgTun0' || source.name === 'OpkgTun0')) iface = source;
    // Unexpected object shapes must not be interpreted as a missing tunnel.
    if (!iface && Object.keys(source).length &&
        !Object.values(source).some(x => object(x) && ('state' in x || 'type' in x || 'id' in x))) {
      throw new Error('RCI_FORMAT');
    }
  } else throw new Error('RCI_FORMAT');
  if (!iface) return {label: 'Не найден в NDM', tone: 'warn', address: '—', state: '—', link: '—'};
  if (!object(iface)) throw new Error('RCI_FORMAT');
  const state = text(iface.state);
  const link = text(iface.link);
  const up = state === 'up' && link === 'up';
  const down = state === 'down' || link === 'down';
  return {
    label: up ? 'Интерфейс поднят' : down ? 'Интерфейс не готов' : 'Состояние требует проверки',
    tone: up ? 'ok' : 'warn', address: text(iface.address), state, link,
  };
}
