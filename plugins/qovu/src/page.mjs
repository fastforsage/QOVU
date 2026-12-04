import {versionInfo, tunnelInfo} from './status.mjs';

export function createInstance(container, ctx) {
  const root = document.createElement('section');
  root.className = 'qovu-page';
  root.lang = 'ru';
  // Constant markup only. All router data is assigned with textContent.
  root.innerHTML = `
    <style>
      .qovu-page{font-family:var(--mndw-font-sans,system-ui,sans-serif);color:inherit;padding:clamp(16px,4vw,40px);max-width:1120px;margin:auto;line-height:1.55}
      .qovu-page *{box-sizing:border-box}
      .qovu-page .qovu-top{display:flex;align-items:center;justify-content:space-between;gap:20px;flex-wrap:wrap}
      .qovu-page .qovu-brand{font-size:12px;letter-spacing:.2em;font-weight:700;color:#6599bd}
      .qovu-page h1{font-size:32px;letter-spacing:-.04em;margin:4px 0}
      .qovu-page p{margin:8px 0;opacity:.8}
      .qovu-page .qovu-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,260px),1fr));gap:16px;margin:26px 0}
      .qovu-page .qovu-card{border:1px solid #8899aa55;border-radius:16px;padding:22px;background:#8295aa08}
      .qovu-page h2{font-size:18px;margin:0 0 18px}
      .qovu-page .qovu-status{display:inline-block;border-radius:6px;padding:4px 9px;background:#8295aa20;font-size:13px;margin-bottom:14px}
      .qovu-page .qovu-status[data-tone=ok]{background:#26987522;color:#299879}
      .qovu-page .qovu-status[data-tone=warn]{background:#b98b2822;color:#b78a2d}
      .qovu-page dl{display:grid;grid-template-columns:auto 1fr;gap:10px 16px;margin:0;font-size:14px}
      .qovu-page dt{opacity:.65}.qovu-page dd{margin:0;overflow-wrap:anywhere}
      .qovu-page button{font:inherit;border:1px solid #66899c66;border-radius:9px;padding:10px 18px;background:#46748a22;color:inherit;cursor:pointer}
      .qovu-page button:disabled{opacity:.5;cursor:wait}.qovu-page button:focus-visible{outline:3px solid #6599bd;outline-offset:3px}
      .qovu-page .qovu-note{border-left:3px solid #6599bd;padding:4px 16px;font-size:14px}
      .qovu-page .qovu-footer{margin-top:24px;font-size:12px;opacity:.6}
    </style>
    <header class="qovu-top"><div><div class="qovu-brand">QOVU / CONTROL</div><h1>Приватное соединение</h1><p>Диагностика роутера и туннельного интерфейса</p></div><button type="button" data-id="refresh">Обновить статус</button></header>
    <div class="qovu-grid">
      <article class="qovu-card"><h2>Роутер</h2><div class="qovu-status" data-id="router-status" role="status">Ожидание</div><dl><dt>Модель</dt><dd data-id="model">—</dd><dt>KeeneticOS</dt><dd data-id="firmware">—</dd><dt>Панель</dt><dd>mndw · целевая версия 0.4.3</dd></dl></article>
      <article class="qovu-card"><h2>Туннель</h2><div class="qovu-status" data-id="tunnel-status" role="status">Ожидание</div><dl><dt>NDM</dt><dd>OpkgTun0</dd><dt>Linux</dt><dd>opkgtun0 · ожидаемое имя</dd><dt>State / link</dt><dd data-id="state">—</dd><dt>IP</dt><dd data-id="address">—</dd></dl></article>
      <article class="qovu-card"><h2>Сервис QOVU</h2><div class="qovu-status" data-tone="warn">Не настроен в плагине</div><p>API сервиса ещё не подключён. Состояние gRPC-соединения и передача данных не проверяются.</p></article>
    </div>
    <aside class="qovu-note">Режим только для чтения. Плагин не меняет маршруты, DNS, firewall или настройки туннеля. Поднятый интерфейс не подтверждает работоспособность gRPC-соединения.</aside>
    <div class="qovu-footer" data-id="updated" aria-live="polite">QOVU 0.1.0 · без внешних запросов и телеметрии</div>`;
  container.append(root);
  const el = name => root.querySelector(`[data-id="${name}"]`);
  const put = (name, value) => { el(name).textContent = value; };
  const badge = (name, value, tone) => { put(name, value); el(name).dataset.tone = tone; };
  const button = el('refresh');
  let disposed = false;
  let busy = false;
  let active;
  async function refresh() {
    if (disposed || busy) return;
    busy = true;
    button.disabled = true;
    active = new AbortController();
    const controller = active;
    const timer = setTimeout(() => controller.abort(), 7000);
    badge('router-status', 'Проверка…', '');
    badge('tunnel-status', 'Проверка…', '');
    // Clear old values so a failed refresh never displays stale data as live.
    for (const key of ['model', 'firmware', 'state', 'address']) put(key, '—');
    const read = path => ctx.device.rci.query({path}, {signal: controller.signal});
    try {
      const results = await Promise.allSettled([read('show.version'), read('show.interface')]);
      if (disposed) return;
      if (results[0].status === 'fulfilled') {
        try {
          const data = versionInfo(results[0].value);
          put('model', data.model); put('firmware', data.firmware);
          badge('router-status', 'RCI доступен', 'ok');
        } catch { badge('router-status', 'Ответ RCI не распознан или содержит ошибку', 'warn'); }
      } else badge('router-status', 'Нет ответа RCI / доступ запрещён', 'warn');
      if (results[1].status === 'fulfilled') {
        try {
          const data = tunnelInfo(results[1].value);
          badge('tunnel-status', data.label, data.tone);
          put('state', `${data.state} / ${data.link}`); put('address', data.address);
        } catch { badge('tunnel-status', 'Ответ RCI не распознан или содержит ошибку', 'warn'); }
      } else badge('tunnel-status', 'Состояние недоступно', 'warn');
      put('updated', `Последняя попытка проверки: ${new Date().toLocaleTimeString('ru-RU')} · QOVU 0.1.0`);
    } finally {
      clearTimeout(timer);
      busy = false;
      if (!disposed) button.disabled = false;
    }
  }
  button.addEventListener('click', refresh);
  void refresh();
  return {
    unmount() {
      disposed = true;
      active?.abort();
      button.removeEventListener('click', refresh);
      root.remove();
    },
  };
}
