// Shared by all screens: icons, data, parts and behaviour.
const ICONS = {"sun": "<circle cx=\"12\" cy=\"12\" r=\"4\" /> <path d=\"M12 2v2\" /> <path d=\"M12 20v2\" /> <path d=\"m4.93 4.93 1.41 1.41\" /> <path d=\"m17.66 17.66 1.41 1.41\" /> <path d=\"M2 12h2\" /> <path d=\"M20 12h2\" /> <path d=\"m6.34 17.66-1.41 1.41\" /> <path d=\"m19.07 4.93-1.41 1.41\" />", "monitor": "<rect width=\"20\" height=\"14\" x=\"2\" y=\"3\" rx=\"2\" /> <line x1=\"8\" x2=\"16\" y1=\"21\" y2=\"21\" /> <line x1=\"12\" x2=\"12\" y1=\"17\" y2=\"21\" />", "house": "<path d=\"M15 21v-8a1 1 0 0 0-1-1h-4a1 1 0 0 0-1 1v8\" /> <path d=\"M3 10a2 2 0 0 1 .709-1.528l7-6a2 2 0 0 1 2.582 0l7 6A2 2 0 0 1 21 10v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z\" />", "film": "<rect width=\"18\" height=\"18\" x=\"3\" y=\"3\" rx=\"2\" /> <path d=\"M7 3v18\" /> <path d=\"M3 7.5h4\" /> <path d=\"M3 12h18\" /> <path d=\"M3 16.5h4\" /> <path d=\"M17 3v18\" /> <path d=\"M17 7.5h4\" /> <path d=\"M17 16.5h4\" />", "camera": "<path d=\"M13.997 4a2 2 0 0 1 1.76 1.05l.486.9A2 2 0 0 0 18.003 7H20a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V9a2 2 0 0 1 2-2h1.997a2 2 0 0 0 1.759-1.048l.489-.904A2 2 0 0 1 10.004 4z\" /> <circle cx=\"12\" cy=\"13\" r=\"3\" />", "archive": "<rect width=\"20\" height=\"5\" x=\"2\" y=\"3\" rx=\"1\" /> <path d=\"M4 8v11a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8\" /> <path d=\"M10 12h4\" />", "sparkles": "<path d=\"M11.017 2.814a1 1 0 0 1 1.966 0l1.051 5.558a2 2 0 0 0 1.594 1.594l5.558 1.051a1 1 0 0 1 0 1.966l-5.558 1.051a2 2 0 0 0-1.594 1.594l-1.051 5.558a1 1 0 0 1-1.966 0l-1.051-5.558a2 2 0 0 0-1.594-1.594l-5.558-1.051a1 1 0 0 1 0-1.966l5.558-1.051a2 2 0 0 0 1.594-1.594z\" /> <path d=\"M20 2v4\" /> <path d=\"M22 4h-4\" /> <circle cx=\"4\" cy=\"20\" r=\"2\" />", "circle-help": "<circle cx=\"12\" cy=\"12\" r=\"10\" /> <path d=\"M9 9.5a3 2.5 0 0 1 6 0c0 2-2 2-3 3.5\" /> <path d=\"M12 17h.01\" />", "search": "<path d=\"m21 21-4.34-4.34\" /> <circle cx=\"11\" cy=\"11\" r=\"8\" />", "plus": "<path d=\"M5 12h14\" /> <path d=\"M12 5v14\" />", "layout-grid": "<rect width=\"7\" height=\"7\" x=\"3\" y=\"3\" rx=\"1\" /> <rect width=\"7\" height=\"7\" x=\"14\" y=\"3\" rx=\"1\" /> <rect width=\"7\" height=\"7\" x=\"14\" y=\"14\" rx=\"1\" /> <rect width=\"7\" height=\"7\" x=\"3\" y=\"14\" rx=\"1\" />", "list": "<path d=\"M3 5h.01\" /> <path d=\"M3 12h.01\" /> <path d=\"M3 19h.01\" /> <path d=\"M8 5h13\" /> <path d=\"M8 12h13\" /> <path d=\"M8 19h13\" />", "ellipsis": "<circle cx=\"12\" cy=\"12\" r=\"1\" /> <circle cx=\"19\" cy=\"12\" r=\"1\" /> <circle cx=\"5\" cy=\"12\" r=\"1\" />", "play": "<path d=\"M5 5a2 2 0 0 1 3.008-1.728l11.997 6.998a2 2 0 0 1 .003 3.458l-12 7A2 2 0 0 1 5 19z\" />", "triangle-alert": "<path d=\"m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3\" /> <path d=\"M12 9v4\" /> <path d=\"M12 17h.01\" />", "folder": "<path d=\"M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z\" />", "folder-plus": "<path d=\"M12 10v6\" /> <path d=\"M9 13h6\" /> <path d=\"M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z\" />", "folder-open": "<path d=\"m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2\" />", "tag": "<path d=\"M12.586 2.586A2 2 0 0 0 11.172 2H4a2 2 0 0 0-2 2v7.172a2 2 0 0 0 .586 1.414l8.704 8.704a2.426 2.426 0 0 0 3.42 0l6.58-6.58a2.426 2.426 0 0 0 0-3.42z\" /> <circle cx=\"7.5\" cy=\"7.5\" r=\".5\" fill=\"currentColor\" />", "bookmark": "<path d=\"M17 3a2 2 0 0 1 2 2v15a1 1 0 0 1-1.496.868l-4.512-2.578a2 2 0 0 0-1.984 0l-4.512 2.578A1 1 0 0 1 5 20V5a2 2 0 0 1 2-2z\" />", "check": "<path d=\"M20 6 9 17l-5-5\" />", "x": "<path d=\"M18 6 6 18\" /> <path d=\"m6 6 12 12\" />", "chevron-right": "<path d=\"m9 18 6-6-6-6\" />", "chevron-down": "<path d=\"m6 9 6 6 6-6\" />", "captions": "<rect width=\"18\" height=\"14\" x=\"3\" y=\"5\" rx=\"2\" ry=\"2\" /> <path d=\"M7 15h4m4 0h2M7 11h2m4 0h4\" />", "audio-lines": "<path d=\"M2 10v3\" /> <path d=\"M6 6v11\" /> <path d=\"M10 3v18\" /> <path d=\"M14 8v7\" /> <path d=\"M18 5v13\" /> <path d=\"M22 10v3\" />", "gauge": "<path d=\"m12 14 4-4\" /> <path d=\"M3.34 19a10 10 0 1 1 17.32 0\" />", "palette": "<path d=\"M12 22a1 1 0 0 1 0-20 10 9 0 0 1 10 9 5 5 0 0 1-5 5h-2.25a1.75 1.75 0 0 0-1.4 2.8l.3.4a1.75 1.75 0 0 1-1.4 2.8z\" /> <circle cx=\"13.5\" cy=\"6.5\" r=\".5\" fill=\"currentColor\" /> <circle cx=\"17.5\" cy=\"10.5\" r=\".5\" fill=\"currentColor\" /> <circle cx=\"6.5\" cy=\"12.5\" r=\".5\" fill=\"currentColor\" /> <circle cx=\"8.5\" cy=\"7.5\" r=\".5\" fill=\"currentColor\" />", "bot": "<path d=\"M12 8V4H8\" /> <rect width=\"16\" height=\"12\" x=\"4\" y=\"8\" rx=\"2\" /> <path d=\"M2 14h2\" /> <path d=\"M20 14h2\" /> <path d=\"M15 13v2\" /> <path d=\"M9 13v2\" />", "scissors": "<circle cx=\"6\" cy=\"6\" r=\"3\" /> <path d=\"M8.12 8.12 12 12\" /> <path d=\"M20 4 8.12 15.88\" /> <circle cx=\"6\" cy=\"18\" r=\"3\" /> <path d=\"M14.8 14.8 20 20\" />", "music": "<path d=\"M21 16V3a1 1 0 0 0-1.28-.96l-10 2.917a1 1 0 0 0-.72.96V19\" /> <circle cx=\"18\" cy=\"16\" r=\"3\" /> <circle cx=\"6\" cy=\"19\" r=\"3\" />", "download": "<path d=\"M12 15V3\" /> <path d=\"M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4\" /> <path d=\"m7 10 5 5 5-5\" />", "pause": "<rect x=\"14\" y=\"3\" width=\"5\" height=\"18\" rx=\"1\" /> <rect x=\"5\" y=\"3\" width=\"5\" height=\"18\" rx=\"1\" />", "undo-2": "<path d=\"M9 14 4 9l5-5\" /> <path d=\"M4 9h10.5a5.5 5.5 0 0 1 5.5 5.5 5.5 5.5 0 0 1-5.5 5.5H11\" />", "hard-drive": "<path d=\"M10 16h.01\" /> <path d=\"M2.212 11.577a2 2 0 0 0-.212.896V18a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-5.527a2 2 0 0 0-.212-.896L18.55 5.11A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z\" /> <path d=\"M21.946 12.013H2.054\" /> <path d=\"M6 16h.01\" />", "arrow-right": "<path d=\"M5 12h14\" /> <path d=\"m12 5 7 7-7 7\" />", "star": "<path d=\"M11.525 2.295a.53.53 0 0 1 .95 0l2.31 4.679a2.12 2.12 0 0 0 1.595 1.16l5.166.756a.53.53 0 0 1 .294.904l-3.736 3.638a2.12 2.12 0 0 0-.611 1.878l.882 5.14a.53.53 0 0 1-.771.56l-4.618-2.428a2.12 2.12 0 0 0-1.973 0L6.396 21.01a.53.53 0 0 1-.77-.56l.881-5.139a2.12 2.12 0 0 0-.611-1.879L2.16 9.795a.53.53 0 0 1 .294-.906l5.165-.755a2.12 2.12 0 0 0 1.597-1.16z\" />", "image": "<rect width=\"18\" height=\"18\" x=\"3\" y=\"3\" rx=\"2\" ry=\"2\" /> <circle cx=\"9\" cy=\"9\" r=\"2\" /> <path d=\"m21 15-3.086-3.086a2 2 0 0 0-2.828 0L6 21\" />", "sliders-horizontal": "<path d=\"M10 5H3\" /> <path d=\"M12 19H3\" /> <path d=\"M14 3v4\" /> <path d=\"M16 17v4\" /> <path d=\"M21 12h-9\" /> <path d=\"M21 19h-5\" /> <path d=\"M21 5h-7\" /> <path d=\"M8 10v4\" /> <path d=\"M8 12H3\" />", "crop": "<path d=\"M6 2v14a2 2 0 0 0 2 2h14\" /> <path d=\"M18 22V8a2 2 0 0 0-2-2H2\" />", "copy": "<rect width=\"14\" height=\"14\" x=\"8\" y=\"8\" rx=\"2\" ry=\"2\" /> <path d=\"M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2\" />", "wand-sparkles": "<path d=\"m21.64 3.64-1.28-1.28a1.21 1.21 0 0 0-1.72 0L2.36 18.64a1.21 1.21 0 0 0 0 1.72l1.28 1.28a1.2 1.2 0 0 0 1.72 0L21.64 5.36a1.2 1.2 0 0 0 0-1.72\" /> <path d=\"m14 7 3 3\" /> <path d=\"M5 6v4\" /> <path d=\"M19 14v4\" /> <path d=\"M10 2v2\" /> <path d=\"M7 8H3\" /> <path d=\"M21 16h-4\" /> <path d=\"M11 3H9\" />", "columns-2": "<rect width=\"18\" height=\"18\" x=\"3\" y=\"3\" rx=\"2\" /> <path d=\"M12 3v18\" />", "mic": "<path d=\"M12 19v3\" /> <path d=\"M19 10v2a7 7 0 0 1-14 0v-2\" /> <rect x=\"9\" y=\"2\" width=\"6\" height=\"13\" rx=\"3\" />", "volume-2": "<path d=\"M11 4.702a.705.705 0 0 0-1.203-.498L6.413 7.587A1.4 1.4 0 0 1 5.416 8H3a1 1 0 0 0-1 1v6a1 1 0 0 0 1 1h2.416a1.4 1.4 0 0 1 .997.413l3.383 3.384A.705.705 0 0 0 11 19.298z\" /> <path d=\"M16 9a5 5 0 0 1 0 6\" /> <path d=\"M19.364 18.364a9 9 0 0 0 0-12.728\" />", "clock": "<circle cx=\"12\" cy=\"12\" r=\"10\" /> <path d=\"M12 6v6l4 2\" />", "eye": "<path d=\"M2.062 12.348a1 1 0 0 1 0-.696 10.75 10.75 0 0 1 19.876 0 1 1 0 0 1 0 .696 10.75 10.75 0 0 1-19.876 0\" /> <circle cx=\"12\" cy=\"12\" r=\"3\" />", "maximize": "<path d=\"M8 3H5a2 2 0 0 0-2 2v3\" /> <path d=\"M21 8V5a2 2 0 0 0-2-2h-3\" /> <path d=\"M3 16v3a2 2 0 0 0 2 2h3\" /> <path d=\"M16 21h3a2 2 0 0 0 2-2v-3\" />", "split": "<path d=\"M16 3h5v5\" /> <path d=\"M8 3H3v5\" /> <path d=\"M12 22v-8.3a4 4 0 0 0-1.172-2.872L3 3\" /> <path d=\"m15 9 6-6\" />", "keyboard": "<path d=\"M10 8h.01\" /> <path d=\"M12 12h.01\" /> <path d=\"M14 8h.01\" /> <path d=\"M16 12h.01\" /> <path d=\"M18 8h.01\" /> <path d=\"M6 8h.01\" /> <path d=\"M7 16h10\" /> <path d=\"M8 12h.01\" /> <rect width=\"20\" height=\"16\" x=\"2\" y=\"4\" rx=\"2\" />", "book-open": "<path d=\"M12 5v16\" /> <path d=\"M20.001 19A2 2 0 0 0 22 17V5a2 2 0 0 0-1.999-2L16 3.002A5 5 0 0 0 12 5a5 5 0 0 0-4-2H4a2 2 0 0 0-2 2v12a2 2 0 0 0 1.999 2H8a5 5 0 0 1 4 2 5 5 0 0 1 4-2z\" />", "history": "<path d=\"M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8\" /> <path d=\"M3 3v5h5\" /> <path d=\"M12 7v5l4 2\" />", "scan-face": "<path d=\"M3 7V5a2 2 0 0 1 2-2h2\" /> <path d=\"M17 3h2a2 2 0 0 1 2 2v2\" /> <path d=\"M21 17v2a2 2 0 0 1-2 2h-2\" /> <path d=\"M7 21H5a2 2 0 0 1-2-2v-2\" /> <path d=\"M8 14s1.5 2 4 2 4-2 4-2\" /> <path d=\"M9 9h.01\" /> <path d=\"M15 9h.01\" />", "magnet": "<path d=\"m12 15 4 4\" /> <path d=\"M2.352 10.648a1.205 1.205 0 0 0 0 1.704l2.296 2.296a1.205 1.205 0 0 0 1.704 0l6.029-6.029a1 1 0 1 1 3 3l-6.029 6.029a1.205 1.205 0 0 0 0 1.704l2.296 2.296a1.205 1.205 0 0 0 1.704 0l6.365-6.367A1 1 0 0 0 8.716 4.282z\" /> <path d=\"m5 8 4 4\" />", "mouse-pointer-2": "<path d=\"M13.97 15.76a3 3 0 0 1 1.8-1.8l5.71-2.08a1 1 0 0 0-.1-1.8l-17-7a1 1 0 0 0-1.3 1.3l7 17a1 1 0 0 0 1.86-.04z\" />", "file-video": "<path d=\"M6 22a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.704.706l3.588 3.588A2.4 2.4 0 0 1 20 8v12a2 2 0 0 1-2 2z\" /> <path d=\"M14 2v5a1 1 0 0 0 1 1h5\" /> <path d=\"M15.033 13.44a.647.647 0 0 1 0 1.12l-4.065 2.352a.645.645 0 0 1-.968-.56v-4.704a.645.645 0 0 1 .967-.56z\" />", "square-pen": "<path d=\"M12 3H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7\" /> <path d=\"M18.375 2.625a1 1 0 0 1 3 3l-9.013 9.014a2 2 0 0 1-.853.505l-2.873.84a.5.5 0 0 1-.62-.62l.84-2.873a2 2 0 0 1 .506-.852z\" />", "moon": "<path d=\"M20.985 12.486a9 9 0 1 1-9.473-9.472c.405-.022.617.46.402.803a6 6 0 0 0 8.268 8.268c.344-.215.825-.004.803.401\" />"}
const icon = (name, size = 16) => `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${ICONS[name] || ''}</svg>`
const param = name => new URLSearchParams(location.search).get(name)
const $ = (q, root = document) => root.querySelector(q), $$ = (q, root = document) => [...root.querySelectorAll(q)]
const esc = t => String(t).replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c])
const n = v => new Intl.NumberFormat('en').format(v)

// MARK: Theme
const THEMES = [['Dark', 'moon'], ['Light', 'sun'], ['Match System', 'monitor']]
/** What was chosen in the menu stays for the next screen, in the name of the window, until the option of the design changes. */
const theme = { asked: param('theme') || '' }
{ const [of, chosen, asked] = window.name.split('|'); theme.now = of === 'theme' && asked === theme.asked ? chosen : theme.asked || 'Dark' }
function setTheme(name) {
  theme.now = name
  const light = name === 'Light' || name === 'Match System' && matchMedia('(prefers-color-scheme: light)').matches
  document.documentElement.dataset.theme = light ? 'light' : 'dark'
  window.name = `theme|${name}|${theme.asked}`
}
setTheme(theme.now)
matchMedia('(prefers-color-scheme: light)').addEventListener('change', () => setTheme(theme.now))
function themeMenu(button) {
  if ($('.menu')) return $('.menu').remove()
  button.insertAdjacentHTML('afterend', `<div class="menu" style="right:0;top:34px;min-width:180px" role="menu">${THEMES.map(([t, i]) => `<button role="menuitemradio" aria-checked="${t === theme.now}">${icon(i)}<span class="grow">${t}</span>${t === theme.now ? icon('check', 14) : ''}</button>`).join('')}</div>`)
  $$('.menu button').forEach((b, i) => b.onclick = () => { setTheme(THEMES[i][0]); $('.menu').remove() })
}

// MARK: Data
const now = new Date('2027-01-02T09:40:00')
const PARTS = {
  studio: { name: 'Studio', icon: 'film', about: 'Edit videos' }, photo: { name: 'Photo', icon: 'camera', about: 'Develop photos' },
  archive: { name: 'Archive', icon: 'archive', about: 'Find footage' }, ai: { name: 'AI', icon: 'sparkles', about: 'Tags to decide' },
}
const WORKS = [
  { id: 'pantai', part: 'studio', name: 'Senang di pantai', pics: ['dusk'], seconds: 252, at: '2027-01-02T07:35', played: .62, state: 'draft' },
  { id: 'ubud', part: 'photo', name: 'Ubud, 28 December', pics: ['rice', 'temple', 'garden'], photos: 214, picked: 38, edited: 21, at: '2027-01-01T21:10' },
  { id: 'kopi', part: 'studio', name: 'Kopi pagi, episode 4', pics: ['coffee'], seconds: 388, at: '2027-01-01T16:02', state: 'changed', agent: true },
  { id: 'kept', part: 'archive', name: 'Kept moments', pics: ['wave', 'beach', 'street', 'stream'], moments: 17, at: '2027-01-01T11:48' },
  { id: 'jakarta', part: 'studio', name: 'Jakarta malam', pics: ['street'], seconds: 107, at: '2026-12-30T22:14', state: 'exported' },
  { id: 'hujan', part: 'studio', name: 'Hujan pertama', pics: ['rain'], seconds: 73, at: '2026-12-29T18:30', state: 'missing' },
  { id: 'canggu', part: 'photo', name: 'Canggu, surf', pics: ['surf', 'shore', 'wave'], photos: 86, picked: 12, edited: 12, at: '2026-12-28T10:05' },
  { id: 'tampaksiring', part: 'studio', name: 'Perjalanan ke Tampaksiring bersama keluarga besar, bagian pertama', pics: ['garden'], seconds: 1134, at: '2026-12-27T20:41', state: 'exported' },
  { id: 'senang', part: 'archive', name: 'Collection: sunset, no people', pics: ['beach', 'dusk', 'shore', 'city'], moments: 42, at: '2026-12-26T09:12' },
  { id: 'gitgit', part: 'studio', name: 'Air terjun Gitgit', pics: ['fall'], seconds: 46, at: '2026-12-24T15:20', state: 'draft' },
  { id: 'jatiluwih', part: 'photo', name: 'Jatiluwih', pics: ['field', 'rice', 'garden'], photos: 341, picked: 0, edited: 0, at: '2026-12-22T17:55' },
  { id: 'kota', part: 'studio', name: 'Kota dari atas', pics: ['city'], seconds: 58, at: '2026-12-20T12:00', state: 'exported' },
  { id: 'pura', part: 'studio', name: 'Pagi di pura', pics: ['temple'], seconds: 164, at: '2026-12-18T08:15', state: 'draft' },
  { id: 'kafe', part: 'photo', name: 'Kafe, menu baru', pics: ['coffee', 'rain', 'street'], photos: 48, picked: 9, edited: 9, at: '2026-12-16T14:20' },
  { id: 'ombak', part: 'studio', name: 'Ombak, 9:16', pics: ['wave'], seconds: 29, at: '2026-12-15T19:33', state: 'exported' },
]
const LIBRARY = { files: 4199, read: 1075, tags: 43, marked: 6 }
const MOMENTS = [
  ['dusk', 'C0412.MP4', 14, 'Bali 2026', 1], ['beach', 'C0409.MP4', 3, 'Bali 2026', 1], ['shore', 'C0398.MP4', 41, 'Bali 2026', 0], ['wave', 'DJI_0071.MP4', 88, 'Bali 2026', 1],
  ['surf', 'C0377.MP4', 22, 'Bali 2026', 0], ['stream', 'C0290.MP4', 9, 'Arsip SSD', 0], ['fall', 'C0288.MP4', 17, 'Arsip SSD', 0], ['city', 'IMG_2207.MOV', 5, 'Bali 2026', 0],
  ['garden', 'C0311.MP4', 63, 'Bali 2026', 0], ['rice', 'C0302.MP4', 30, 'Bali 2026', 0], ['rain', 'IMG_2190.MOV', 2, 'Bali 2026', 0], ['street', 'C0205.MP4', 11, 'Arsip SSD', 0],
].map(([pic, file, at, place, kept]) => ({ pic, file, at, place, kept: !!kept }))
const TAGGED = [
  ['wave', 'DJI_0071.MP4', ['laut', 'ombak', 'drone']], ['rice', 'C0302.MP4', ['sawah', 'pagi']], ['temple', 'C0318.MP4', ['pura', 'jalan']], ['coffee', 'IMG_2144.MOV', ['kopi', 'kafe']],
  ['street', 'C0205.MP4', ['kota', 'malam']], ['stream', 'C0290.MP4', ['air terjun', 'hutan']], ['rain', 'IMG_2190.MOV', ['hujan']],
].map(([pic, file, tags]) => ({ pic, file, tags }))
// Every feature a newcomer may look for, by what one wants to do. `words` are found by search too, also Indonesian ones.
const FEATURES = [
  { id: 'video', group: 'Start', name: 'Make a video', does: 'Choose clips. Kala makes a project and puts them on the timeline.', where: 'Studio', demo: 'timeline', words: 'buat potong video edit cut project', steps: ['Choose your clips.', 'Drag the ends of a clip to shorten it.', 'Press Export.'], go: 'editor.html?state=Clips' },
  { id: 'photos', group: 'Start', name: 'Edit photos', does: 'Open a folder. RAW and JPEG get the same sliders.', where: 'Photo', demo: 'develop', words: 'foto raw develop edit gambar lightroom', steps: ['Open a folder.', 'Pick the good ones with P.', 'Move a slider, then copy the settings to the rest.'], go: 'photo.html' },
  { id: 'find', group: 'Start', name: 'Find a moment', does: 'Describe what you filmed. Kala looks inside your footage.', where: 'Archive', demo: 'find', words: 'cari footage momen klip search', steps: ['Add the folder with your footage.', 'Let Kala read it once.', 'Type what you remember, such as “sunset at the beach”.'], go: 'archive.html' },
  { id: 'voice', group: 'Sound', name: 'Clean up a voice', does: 'Less wind and traffic around speech.', where: 'Studio, Clean Voice', demo: 'voice', words: 'suara bersih noise berisik angin audio', steps: ['Select a clip where someone speaks.', 'Open Audio on the right.', 'Turn on Clean Voice. 70% sounds natural.'], go: 'editor.html?state=Clip+selected&tab=Audio' },
  { id: 'beats', group: 'Sound', name: 'Cut to the beat', does: 'Shows the beat of your music. Clips snap to it.', where: 'Studio, Show Beats', demo: 'beats', words: 'musik ketukan irama beat suara', steps: ['Select the music.', 'Turn on Show beats.', 'Drag a clip until it holds at a mark.'], go: 'editor.html?state=Clip+selected&tab=Audio' },
  { id: 'duck', group: 'Sound', name: 'Lower music under speech', does: 'Music goes down while someone talks.', where: 'Studio, Audio', demo: 'duck', words: 'musik turun volume suara ducking', steps: ['Select a sound.', 'Turn on Lower music while someone speaks.'], go: 'editor.html?state=Clip+selected&tab=Audio' },
  { id: 'captions', group: 'Words', name: 'Add captions', does: 'Writes what is said, word by word.', where: 'Studio, Captions', demo: 'captions', words: 'subtitle teks caption takarir suara ucapan', needs: 'Speech model, 575 MB', steps: ['Open Captions.', 'Press Generate.', 'Click a line to correct it.'], go: 'editor.html?state=Clips&panel=Captions' },
  { id: 'tighten', group: 'Words', name: 'Remove pauses', does: 'Finds silences and “eh”, and shows the list first.', where: 'Studio, Tighten Speech', demo: 'tighten', words: 'jeda diam potong silence filler', needs: 'Speech model, 575 MB', steps: ['Open Captions.', 'Choose Tighten Speech.', 'Uncheck what should stay.'], go: 'editor.html?state=Clips&panel=Captions' },
  { id: 'slow', group: 'Picture', name: 'Smooth slow motion', does: 'Adds new frames, so slow clips do not stutter.', where: 'Studio, Speed', demo: 'slow', words: 'lambat gerak speed kecepatan', steps: ['Select a clip.', 'Set Speed below 1x.', 'Turn on Smooth Slow Motion.'], go: 'editor.html?state=Clip+selected&tab=Speed' },
  { id: 'noise', group: 'Picture', name: 'Clear up dark footage', does: 'Less grain in clips from the evening.', where: 'Studio, Reduce Noise', demo: 'noise', words: 'gelap malam grain bintik noise', steps: ['Select a clip.', 'Choose Low, Medium or High under Reduce Noise.'], go: 'editor.html?state=Clip+selected&tab=Video' },
  { id: 'color', group: 'Picture', name: 'Change the color', does: 'Wheels, looks and LUTs, also for camera log.', where: 'Studio, Color', demo: 'looks', words: 'warna color grading lut log', steps: ['Select a clip.', 'Open Color.', 'Start with a look, then turn it down.'], go: 'editor.html?state=Clip+selected&tab=Color' },
  { id: 'split', group: 'Picture', name: 'Show clips side by side', does: 'Two to four clips in one picture.', where: 'Studio, Split Screen', demo: 'split', words: 'layar bagi dua split screen', steps: ['Put clips above each other.', 'Select them together.', 'Press Split Screen on the right.'], go: 'editor.html?state=Clips' },
  { id: 'reverse', group: 'Picture', name: 'Play it backwards', does: 'Reverses a clip with its sound.', where: 'Studio, Reverse', demo: 'reverse', words: 'mundur balik reverse', steps: ['Select a clip.', 'Press Reverse above the timeline.'], go: 'editor.html?state=Clip+selected' },
  { id: 'looks', group: 'Photo', name: 'Give photos one look', does: 'Copy the settings of one photo to all others.', where: 'Photo, Copy Settings', demo: 'copy', words: 'salin preset sama look foto', steps: ['Edit one photo.', 'Press Copy Settings.', 'Select the others and paste.'], go: 'photo.html' },
  { id: 'similar', group: 'Footage', name: 'Find more like this', does: 'Shows shots that look like the one you chose.', where: 'Archive, Find Similar', demo: 'similar', words: 'mirip serupa similar', steps: ['Open a moment.', 'Press Find Similar.'], go: 'archive.html' },
  { id: 'tags', group: 'Footage', name: 'Tag your footage', does: 'Kala suggests, you decide.', where: 'AI, Suggestions', demo: 'tags', words: 'tag label kategori saran', steps: ['Let Kala read your footage.', 'Accept or turn down the tags.'], go: 'ai.html' },
  { id: 'tidy', group: 'Footage', name: 'Tidy your files', does: 'Moves and renames after you agree with the list.', where: 'Archive, Tidy Files', demo: 'tidy', words: 'rapikan pindah nama file folder', steps: ['Choose a folder in Archive.', 'Press Tidy Files.', 'Check the list, then confirm.'], go: 'archive.html' },
  { id: 'agent', group: 'Help', name: 'Edit with the agent', does: 'Say what you want. It edits, you watch.', where: 'Studio, Agent', demo: 'agent', words: 'claude ai bantu otomatis agent', needs: 'Claude Code', steps: ['Open a project.', 'Press Agent.', 'Ask, such as “cut the pauses”. Undo takes back all of it.'], go: 'editor.html?state=Clips&panel=Agent' },
  { id: 'versions', group: 'Help', name: 'Go back to an earlier version', does: 'Kala keeps older states of each project.', where: 'Studio, Versions', demo: 'versions', words: 'versi lama kembali undo history', steps: ['Press Versions at the top of the editor.', 'Choose a time.'], go: 'editor.html?state=Clips' },
]

// MARK: Words for numbers
const clock = s => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`
function ago(date) {
  const d = new Date(date), h = (now - d) / 36e5
  if (h < 1) return `${Math.max(1, Math.round(h * 60))} min ago`
  if (d.toDateString() === now.toDateString()) return `${Math.round(h)} hours ago`
  if (new Date(now - 864e5).toDateString() === d.toDateString()) return 'Yesterday'
  return h < 24 * 6 ? d.toLocaleDateString('en', { weekday: 'long' }) : d.toLocaleDateString('en', { day: 'numeric', month: 'short' })
}
const STATES = { exported: ['good', 'check', 'Exported'], changed: ['dim', '', 'Changed since export'], draft: ['dim', '', 'Not exported'], missing: ['warn', 'triangle-alert', '2 files missing'] }
function facts(w) {
  if (w.part === 'photo') return w.edited ? `${n(w.edited)} of ${n(w.photos)} edited` : `${n(w.photos)} photos`
  if (w.part === 'archive') return `${n(w.moments)} moments`
  const s = STATES[w.state]
  return s ? `<span class="state ${s[0]}">${s[1] ? icon(s[1], 12) : ''}${s[2]}</span>` : ''
}
const partMark = (part, cls = '') => `<span class="part ${cls}">${icon(PARTS[part].icon, 12)}${PARTS[part].name}</span>`
const pic = (name, style = '') => `<span class="pic pic-${name}" style="${style}"></span>`

// MARK: Parts
const GO = { studio: 'editor.html?state=Clips', photo: 'photo.html?folder=', archive: 'archive.html?set=' }
function cover(w) {
  const p = w.pics
  if (w.part === 'photo') return `<span class="collage">${p.slice(0, 3).map(x => pic(x)).join('')}</span>`
  if (w.part === 'archive') return `<span class="sheet">${p.slice(0, 4).map(x => pic(x)).join('')}</span>`
  return pic(p[0]) + `<span class="on-pic time num">${clock(w.seconds)}</span>`
}
function work(w, { big = false } = {}) {
  const href = w.part === 'studio' ? GO.studio + '&id=' + w.id : GO[w.part] + w.id
  return `<li class="work${big ? ' big' : ''}" data-part="${w.part}" data-id="${w.id}">
    <a class="cover" href="${href}" aria-label="Open ${esc(w.name)}, ${PARTS[w.part].name}">${cover(w)}<span class="on-pic part">${icon(PARTS[w.part].icon, 12)}${PARTS[w.part].name}</span>
      ${big && w.played ? `<span class="playhead"><i style="width:${w.played * 100}%"></i></span>` : ''}</a>
    <div class="text"><div class="name cut" title="${esc(w.name)}">${esc(w.name)}</div>
      <div class="facts">${partMark(w.part, 'in-list')}<span class="cut">${facts(w)}</span><span class="dot" aria-hidden="true">·</span><span style="white-space:nowrap">${ago(w.at)}</span></div></div>
    <button class="more" aria-label="More for ${esc(w.name)}" data-more="${w.id}">${icon('ellipsis', 14)}</button></li>`
}
const wave = (seed, count, base, swing) => Array.from({ length: count }, (_, i) => base + swing * Math.abs(Math.sin(i * 1.7 + seed) * Math.cos(i * .41 + seed)))
const bars = (hs, x, w, color, mid = 50) => hs.map((h, i) => `<rect x="${x + i * w}" y="${mid - h / 2}" width="${w * .6}" height="${h}" rx="1" fill="${color}"/>`).join('')
const clipRect = (x, w, y, c, h = 22) => `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="3" fill="${c}"/>`
const svg = (inner, w = 200, h = 100) => `<svg viewBox="0 0 ${w} ${h}" preserveAspectRatio="xMidYMid slice" class="art" aria-hidden="true">${inner}</svg>`
/** What a feature does, shown instead of told. */
function demo(kind) {
  const A = '#00c1cd', G = 'var(--demo-quiet)', V = '#0f5257', B = '#1d4478', Y = '#ffd60a', layer = 'position:absolute;'
  switch (kind) {
    case 'voice': return svg(bars(wave(1, 22, 26, 34), 8, 4, G) + `<path d="M100 14v72" stroke="var(--text)" stroke-width="1.5"/>` + bars(wave(1, 22, 2, 52).map(h => h < 16 ? 2 : h), 106, 4, A))
    case 'beats': return svg(clipRect(12, 58, 22, V) + clipRect(72, 38, 22, V) + clipRect(112, 78, 22, V) + clipRect(12, 178, 50, B, 30) + bars(wave(3, 42, 4, 18), 15, 4.1, '#5b95da', 64) + [12, 32, 52, 72, 92, 112, 132, 152, 172].map(x => `<rect x="${x - 1}" y="74" width="2" height="8" fill="${Y}"/>`).join('') + `<path d="M72 14v74M112 14v74" stroke="${A}" stroke-width="1"/>`)
    case 'duck': return svg(bars(wave(2, 14, 6, 30), 70, 4.4, A, 32) + bars(wave(5, 43, 10, 22).map((h, i) => i > 13 && i < 28 ? h * .3 : h), 12, 4.1, '#5b95da', 72))
    case 'slow': return svg([0, 1, 2, 3].map(i => `<circle cx="${28 + i * 48}" cy="32" r="8" fill="${G}"/>`).join('') + Array.from({ length: 10 }, (_, i) => `<circle cx="${28 + i * 16}" cy="70" r="8" fill="${A}" opacity="${i % 3 ? .45 : 1}"/>`).join(''))
    case 'tighten': return svg(clipRect(12, 44, 24, V) + clipRect(60, 22, 24, 'var(--demo-cut)') + clipRect(86, 50, 24, V) + clipRect(140, 14, 24, 'var(--demo-cut)') + clipRect(158, 30, 24, V) + clipRect(12, 44, 58, A) + clipRect(58, 50, 58, A) + clipRect(110, 30, 58, A))
    case 'timeline': return pic('dusk', layer + 'inset:0 0 38% 0') + `<span style="position:absolute;inset:62% 0 0 0;background:var(--demo);padding:3% 4%;display:grid;grid-template:1.7fr 1fr / 1.7fr 1fr 1.5fr;gap:4px">${['dusk', 'surf', 'shore'].map(x => `<span style="display:flex;overflow:hidden;border-radius:4px;border:2px solid #0f5257">${pic(x, 'flex:1').repeat(3)}</span>`).join('')}<span style="grid-column:span 2;background:#1d4478;border-radius:4px"></span><span style="position:absolute;left:43%;top:0;bottom:0;width:2px;background:var(--text)"></span></span>`
    case 'develop': return pic('rice', layer + 'inset:0 50% 0 0;background-size:200% 100%;background-position:0 0;filter:brightness(.62) saturate(.5)') + pic('rice', layer + 'inset:0 0 0 50%;background-size:200% 100%;background-position:100% 0;filter:saturate(1.25) contrast(1.05)') + `<span style="${layer}left:50%;top:0;bottom:0;width:2px;margin-left:-1px;background:#fff"></span>`
    case 'find': return `<span class="sheet">${pic('beach')}${pic('street', 'opacity:.3')}${pic('coffee', 'opacity:.3')}${pic('dusk')}</span><span style="${layer}left:12px;right:12px;top:50%;transform:translateY(-50%);background:#000c;border-radius:6px;padding:6px 10px;display:flex;gap:7px;align-items:center;font-size:12px;color:#fff">${icon('search', 13)} sunset at the beach</span>`
    case 'captions': return pic('shore', layer + 'inset:0') + `<span style="${layer}left:0;right:0;bottom:12px;text-align:center;color:#fff;font-weight:800;font-size:14px;text-shadow:0 1px 2px #000,0 0 3px #000">we stayed <b style="color:#4ade80">until</b> dark</span>`
    case 'noise': return pic('street', layer + 'inset:0;filter:brightness(1.7)') + `<span style="${layer}inset:0 50% 0 0;background:repeating-radial-gradient(circle at 17% 32%,#fff3 0 1px,#0005 1px 2.3px,transparent 2.3px 3.1px);mix-blend-mode:overlay"></span><span style="${layer}left:50%;top:0;bottom:0;width:2px;background:#fff"></span>`
    case 'looks': return ['', 'saturate(1.5) hue-rotate(-14deg)', 'grayscale(1) contrast(1.15)'].map((f, i) => pic('city', `${layer}top:0;bottom:0;left:${i * 33.4}%;width:33.4%;background-size:300% 100%;background-position:${i * 50}% 0;filter:${f || 'none'}`)).join('')
    case 'split': return pic('surf', layer + 'inset:0 50.5% 0 0') + pic('wave', layer + 'inset:0 0 0 50.5%')
    case 'reverse': return svg([0, 1, 2, 3, 4].map(i => `<rect x="${16 + i * 35}" y="32" width="29" height="36" rx="3" fill="${V}" opacity="${1 - i * .16}"/>`).join('') + `<path d="M150 82H50m0 0l9-7m-9 7l9 7" stroke="${A}" stroke-width="2.4" fill="none" stroke-linecap="round" stroke-linejoin="round"/>`)
    case 'copy': return `<span style="${layer}inset:0;display:grid;grid-template-columns:1.6fr 1fr 1fr;gap:2px">${pic('field', 'filter:saturate(1.35) sepia(.25)')}${pic('garden', 'filter:saturate(1.35) sepia(.25)')}${pic('temple', 'filter:saturate(1.35) sepia(.25)')}</span><span style="${layer}left:8px;bottom:8px;background:var(--accent);color:var(--on-accent);border-radius:4px;padding:4px">${icon('copy', 13)}</span>`
    case 'similar': return `<span style="${layer}inset:0;display:grid;grid-template-columns:1.5fr 1fr 1fr;gap:2px">${pic('beach', 'box-shadow:inset 0 0 0 2px var(--accent)')}${pic('dusk')}${pic('shore')}</span>`
    case 'tags': return pic('wave', layer + 'inset:0') + `<span style="${layer}left:8px;bottom:8px;display:flex;gap:5px">${['laut', 'ombak'].map(t => `<span style="background:#000c;border-radius:20px;padding:2px 9px;font-size:11px;display:flex;gap:4px;align-items:center;color:#fff">${t}${icon('check', 11)}</span>`).join('')}</span>`
    case 'tidy': return svg([[14, 0], [14, 1], [14, 2]].map(([x, i]) => `<rect x="${x}" y="${20 + i * 22}" width="52" height="14" rx="3" fill="${G}"/>`).join('') + `<path d="M76 49h26m0 0l-7-6m7 6l-7 6" stroke="${A}" stroke-width="2.2" fill="none" stroke-linecap="round"/>` + `<path d="M116 24h16l5 5h48v44h-69z" fill="${V}"/>` + [0, 1, 2].map(i => `<rect x="124" y="${37 + i * 11}" width="${52 - i * 8}" height="6" rx="2" fill="#9fdfe3"/>`).join(''))
    case 'agent': return svg(`<rect x="64" y="14" width="122" height="24" rx="8" fill="var(--hover)"/><text x="74" y="30" font-size="11" fill="var(--text)" font-family="system-ui">Cut the pauses</text>` + clipRect(14, 46, 58, V) + clipRect(62, 34, 58, V) + clipRect(98, 60, 58, V) + `<path d="M104 52l4.4 15 3.4-6 6.6-1.4z" fill="${A}"/>`)
    case 'versions': return svg([['09:12', 1], ['08:40', .6], ['Yesterday', .4]].map(([t, o], i) => `<circle cx="28" cy="${26 + i * 25}" r="5" fill="${i ? G : A}"/><rect x="44" y="${17 + i * 25}" width="138" height="18" rx="4" fill="var(--control)" opacity="${o}"/><text x="52" y="${30 + i * 25}" font-size="10.5" fill="var(--text)" font-family="system-ui">${t}</text>`).join('') + `<path d="M28 31v15m0 10v15" stroke="${G}" stroke-width="1.5"/>`)
  }
  return ''
}
const task = f => `<li><button class="task" data-feature="${f.id}"><span class="demo">${demo(f.demo)}</span><span class="say"><h3>${f.name}</h3><p>${f.where}</p></span></button></li>`
const need = (ic, text, label, href, cls = '') => `<li>${icon(ic)}<span class="grow cut">${text}</span><a class="btn link ${cls}" href="${href}">${label}</a></li>`

// MARK: Shell
function shell(current, { status = '' } = {}) {
  const items = [['index', 'house', 'Home'], ['studio', 'film', 'Studio'], ['photo', 'camera', 'Photo'], ['archive', 'archive', 'Archive'], ['ai', 'sparkles', 'AI']]
  const link = ([id, ic, name], cls = '') => `<a href="${id}.html" class="${cls}" ${id === current ? 'aria-current="page"' : ''}><span class="tile">${icon(ic, 20)}</span>${name}</a>`
  document.body.insertAdjacentHTML('afterbegin', `<div class="app"><header class="top"><div class="lights" aria-hidden="true"><i></i><i></i><i></i></div>
    <button class="field search" id="open-search">${icon('search', 14)}<span class="grow" style="color:var(--hint)">Search work, footage and features</span><kbd>⌘K</kbd></button>
    <div class="top-right">${status}<span style="position:relative"><button class="btn icon plain" id="theme" aria-label="Theme" title="Theme">${icon('sun')}</button></span></div></header>
    <nav class="side" aria-label="Kala">${items.map(i => link(i)).join('')}${link(['guide', 'book-open', 'Guide'], 'last')}</nav></div>`)
  $('.app').append($('main'))
  $('#open-search').onclick = () => search()
  $('#theme').onclick = e => { e.stopPropagation(); themeMenu(e.currentTarget) }
}

// MARK: Search
function search(start = '') {
  if ($('.found')) return
  const veil = document.createElement('div')
  veil.className = 'veil'
  veil.innerHTML = `<div class="found" role="dialog" aria-label="Search"><label class="field">${icon('search', 17)}<input aria-label="Search" placeholder="Try “voice”, “suara bersih” or “ubud”" value="${esc(start)}"></label><ul></ul></div>`
  document.body.append(veil)
  const input = $('input', veil), list = $('ul', veil), close = () => veil.remove()
  let at = 0
  const rows = () => {
    const q = input.value.trim().toLowerCase(), hit = t => q.split(/\s+/).every(w => t.toLowerCase().includes(w))
    const works = WORKS.filter(w => q ? hit(w.name + ' ' + PARTS[w.part].name) : true).slice(0, q ? 4 : 3), features = FEATURES.filter(f => q ? hit(`${f.name} ${f.where} ${f.words} ${f.does}`) : ['voice', 'captions', 'find'].includes(f.id)).slice(0, 5)
    list.innerHTML = (works.length ? `<li class="group">${q ? 'Work' : 'Recent'}</li>` + works.map(w => `<li><a class="hit" href="${w.part === 'studio' ? GO.studio : GO[w.part] + w.id}"><span class="thumb">${pic(w.pics[0], 'position:absolute;inset:0')}</span><span class="grow cut">${esc(w.name)}</span><span class="dim small">${PARTS[w.part].name}, ${ago(w.at)}</span></a></li>`).join('') : '')
      + (features.length ? `<li class="group">What Kala can do</li>` + features.map(f => `<li><button class="hit" data-feature="${f.id}"><span class="thumb"><span class="demo" style="position:absolute;inset:0">${demo(f.demo)}</span></span><span class="grow">${f.name}</span><span class="dim small">${f.where}</span></button></li>`).join('') : '')
      + (q ? `<li class="group">Footage</li><li><a class="hit" href="archive.html?q=${encodeURIComponent(input.value.trim())}"><span class="thumb">${icon('archive', 15)}</span><span class="grow cut">Search your footage for “${esc(input.value.trim())}”</span><kbd>⌘↩</kbd></a></li>` : '')
    at = 0; mark()
  }
  const mark = () => $$('.hit', list).forEach((h, i) => { h.setAttribute('aria-selected', i === at); if (i === at) h.scrollIntoView({ block: 'nearest' }) })
  input.oninput = rows
  veil.onclick = e => { if (e.target === veil) close() }
  veil.addEventListener('keydown', e => {
    const hits = $$('.hit', list)
    if (e.key === 'Escape') { close(); $('#open-search')?.focus() }
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); at = (at + (e.key === 'ArrowDown' ? 1 : -1) + hits.length) % hits.length; mark() }
    if (e.key === 'Enter' && document.activeElement === input) { e.preventDefault(); (e.metaKey ? hits.at(-1) : hits[at])?.click() }
  })
  rows(); input.focus()
}
addEventListener('keydown', e => { if ((e.metaKey || e.ctrlKey) && e.key === 'k') { e.preventDefault(); search() } })

// MARK: Layers
function toast(text, undo) {
  $('.toast')?.remove()
  document.body.insertAdjacentHTML('beforeend', `<div class="toast" role="status"><span>${text}</span>${undo ? '<button class="btn link">Undo</button>' : ''}</div>`)
  const t = $('.toast')
  if (undo) $('button', t).onclick = () => { undo(); t.remove() }
  setTimeout(() => t.remove(), 6000)
}
function dialog(html) {
  const d = document.createElement('dialog')
  d.innerHTML = html
  document.body.append(d); d.onclose = () => d.remove()
  d.addEventListener('click', e => { if (e.target === d || e.target.closest('[data-close]')) d.close() })
  d.showModal(); return d
}
/** A feature: what it does, how, and one button that opens it in its place. */
function feature(id) {
  const f = FEATURES.find(x => x.id === id)
  if (!f) return
  $('.veil')?.remove()
  dialog(`<span class="demo" style="height:210px">${demo(f.demo)}</span><div class="body"><div><h2>${f.name}</h2><p class="dim">${f.does}</p></div>
    <ol style="margin:0;padding-left:18px;display:grid;gap:5px">${f.steps.map(s => `<li>${s}</li>`).join('')}</ol>
    <p class="small dim">${f.where}${f.needs ? `. Needs once: ${f.needs}` : ''}</p></div>
    <div class="foot"><button class="btn" data-close>Close</button><a class="btn main" href="${f.go}">${f.group === 'Start' ? f.name : f.where.startsWith('Studio') ? 'Try It on a Clip' : 'Open ' + f.where.split(',')[0]}</a></div>`)
}
addEventListener('click', e => {
  const f = e.target.closest('[data-feature]'), m = e.target.closest('[data-more]')
  if (f) feature(f.dataset.feature)
  if (!e.target.closest('.menu')) $('.menu')?.remove()
  if (m) {
    e.preventDefault()
    const w = WORKS.find(x => x.id === m.dataset.more), li = m.closest('.work')
    m.insertAdjacentHTML('afterend', `<div class="menu" style="right:6px;top:32px"><button>${icon('folder-open')}Show in Finder</button>${w.part === 'studio' ? `<button>${icon('copy')}Duplicate</button><button>${icon('history')}Versions</button>` : ''}<hr><button data-hide>${icon('x')}Remove from Home</button></div>`)
    const menu = $('.menu')
    $$('button', menu).forEach(b => b.onclick = () => {
      menu.remove()
      if (b.dataset.hide === undefined) return toast(`${b.textContent}: ${esc(w.name)}`)
      li.classList.add('hide'); toast('Removed from Home. Your files stay.', () => li.classList.remove('hide'))
    })
  }
})
/** Choosing files comes first, the project after it: a cancel leaves nothing behind. */
function chooseClips() {
  const files = [['dusk', 'C0412.MP4', '0:48'], ['wave', 'DJI_0071.MP4', '2:11'], ['shore', 'C0398.MP4', '1:02'], ['surf', 'C0377.MP4', '0:33']]
  const d = dialog(`<div class="body"><div><h2>Choose your clips</h2><p class="dim">They go on the timeline in this order. You can add more later.</p></div>
    <div style="display:grid;grid-template-columns:repeat(4,1fr);gap:10px">${files.map(([p, f, t], i) => `<label style="cursor:pointer"><span style="position:relative;display:block;height:74px;border-radius:6px;overflow:hidden">${pic(p, 'position:absolute;inset:0')}<input type="checkbox" ${i < 3 ? 'checked' : ''} style="position:absolute;left:6px;top:6px;accent-color:var(--accent)"><span class="on-pic time num">${t}</span></span><span class="small cut" style="display:block;margin-top:4px">${f}</span></label>`).join('')}</div>
    <button class="btn link" id="nothing">Start with an empty project</button></div>
    <div class="foot"><button class="btn" data-close>Cancel</button><button class="btn main" id="make">Make Video</button></div>`)
  const count = () => { const c = $$('input:checked', d).length; $('#make', d).disabled = !c; $('#make', d).textContent = c ? `Make Video from ${c} Clip${c > 1 ? 's' : ''}` : 'Make Video' }
  d.oninput = count; count()
  $('#make', d).onclick = () => location.href = 'editor.html?state=Clips&new=1'
  $('#nothing', d).onclick = () => location.href = 'editor.html?state=Empty'
}
