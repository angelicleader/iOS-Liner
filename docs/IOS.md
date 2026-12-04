# Liner for iOS (iPhone 8 · iOS 16.7.16 · Dopamine Rootless · TrollStore Lite)

Порт **Liner** на iOS с полной адаптацией дизайна, стиля и функционала под **iPhone 8 (arm64, 375×667pt)**, **iOS 16.7.16**, **Dopamine (Rootless `/var/jb`)** и **TrollStore Lite** — **без подписи (No Signed / ad-hoc ldid)**.

---

## Что работает (1:1 с оригинальным Liner)

- **Официальные запросы к серверу `api.tryliner.fun`** — используется оригинальный WebAssembly request signer (`electron/signer.ts`), генерирующий те же заголовки `x-liner-signature`, `x-liner-timestamp`, `x-liner-nonce`, подпись обложек (`signCoverUrl`) и `x-liner-edge`.
- **Авторизация** — вход по Email/Паролю, регистрация, сброс пароля, OAuth через **Google** и **Discord** (через `SFSafariViewController`), автоматическое обновление токенов (`POST /v1/auth/refresh`) и Cloudflare Turnstile (`HumanCheckNotice`).
- **Воспроизведение и фоновый режим** — `AVAudioSession (.playback)` с работой при заблокированном экране, управление с экрана блокировки, Пункта управления и AirPods (`MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`), автовыбор аппаратного **AAC (m4a)** для YouTube-потоков на iOS 16.7.16, поддержка R2 / SoundCloud / локальных файлов (через iOS Files picker) и сохранённых офлайн-треков с HTTP 206 Byte-Range перемоткой.
- **Встроенный локальный HTTP + CORS/Edge прокси (`127.0.0.1:47821`)** — решает CORS для `api.tryliner.fun`, YouTube, SoundCloud, R2 и обложек (чтобы работали WebAudio EQ / Speed / Pitch и WebGL-шейдер Kawarp), а также запускает веб-приложение в Secure Context (`crypto.subtle` + `WebAssembly` + `IndexedDB`).
- **Адаптация дизайна под iPhone 8 (375×667pt)**:
  - Оригинальные цвета, шрифт SF Pro, фисташковый акцент (`#dcf4ca` / `#c4e8a8`), тёмная и светлая темы, Kawarp WebGL фон, послоговые тексты песен (`CanvasLyricsView`).
  - Нижняя стеклянная панель навигации (`IosTabBar`) вместо десктопного сайдбара.
  - Плавающий компактный мини-плеер (`IosMiniPlayer`) над таббаром.
  - Портретный полноэкранный плеер (`IosFullscreenPlayer`) с переключателем **Плеер / Текст**, свайпом вниз для закрытия и нижними шторками для **Очереди**, **Эквалайзера** и **Скорости/Тональности**.
  - Полноэкранные мобильные настройки (`SettingsModal`) без лишних десктопных вкладок.
  - Тактильный отклик (`UIImpactFeedbackGenerator` / `UISelectionFeedbackGenerator`) и поддержка диплинков `liner://`.

---

## Сборка (No Signed / Без сертификата Apple)

### Вариант 1 — Автоматическая сборка через GitHub Actions (Mac не нужен)

1. Откройте вкладку **Actions** в репозитории на GitHub.
2. Выберите workflow **Build Liner iOS (Unsigned IPA & Rootless DEB)** → **Run workflow**.
3. После завершения скачайте готовые артефакты:
   - **`Liner-iOS-Unsigned-IPA`** → `Liner-iOS-<version>-unsigned.ipa` (для **TrollStore Lite**).
   - **`Liner-iOS-Rootless-DEB`** → `com.hkamori.liner_<version>_iphoneos-arm64.deb` (для **Dopamine Rootless**).

### Вариант 2 — Локальная сборка на macOS

Требования: Xcode 15+, Node.js 22+, pnpm 10+, `brew install xcodegen dpkg ldid`.

```bash
pnpm install
bash scripts/ios/build-ipa.sh
bash scripts/ios/build-rootless-deb.sh
```

Готовые файлы появятся в `release/`:

- `release/Liner-iOS-<version>-unsigned.ipa`
- `release/com.hkamori.liner_<version>_iphoneos-arm64.deb`

---

## Установка на iPhone 8 (iOS 16.7.16)

### Через TrollStore Lite (рекомендуется)

1. Передайте `Liner-iOS-<version>-unsigned.ipa` на iPhone (AirDrop, Telegram, Filza и т.д.).
2. Нажмите **Поделиться → TrollStore Lite** (или откройте `.ipa` внутри TrollStore Lite) и нажмите **Install**.
3. Приложение установится без сертификата и без ограничения 7 дней.

### Через Dopamine Rootless (Sileo / Zebra / Filza)

1. Передайте `com.hkamori.liner_<version>_iphoneos-arm64.deb` на iPhone.
2. Откройте `.deb` через **Sileo** / **Zebra** / **Filza** и установите.
3. `postinst` установит приложение в `/var/jb/Applications/Liner.app` и автоматически выполнит `uicache`.
