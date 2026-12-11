## تغییرات این نسخه / What's new

**فارسی**
- هسته‌ی Xray همیشه آخرین نسخه (نسخه‌ی هسته در تنظیمات و صفحه‌ی اصلی نمایش داده می‌شود)
- نسخه‌ی ویندوز (نصب‌کننده + قابل حمل) و نسخه‌ی مک (dmg)
- تست سرورها مثل Happ: نتیجه‌ی هر سرور همان لحظه می‌آید و لیست با انیمیشن مرتب می‌شود
- با ضربه روی هر سرور، حالت دستی می‌شود و همان لحظه وصل می‌شود؛ آخرین سرور متصل‌شده یادآوری می‌شود
- ساب هر بار باز شدن برنامه، هر بار اتصال و هر ۱ ساعت به‌روز می‌شود؛ ساب‌ها و کانفیگ‌های دستی جدا نمایش داده می‌شوند
- خواندن ساب فیلترشده (DNS-over-HTTPS، آدرس پشتیبان fallback-url و moved-permanently-to)
- نمایش نوع اینترنت (همراه اول، ایرانسل، رایتل، وای‌فای و شرکت ارائه‌دهنده)
- پروتکل‌های بیشتر: Hysteria2، WireGuard، SOCKS، XHTTP و ...؛ برنامه‌های سیستمی در پروکسی برنامه‌ها
- پرچم همه‌ی کشورها (ویندوز و مک هم)؛ اسکن و ساخت QR؛ اصلاح نمایش متن روی گوشی‌های مختلف

- پیام‌های کوتاه (مثل «ساب به‌روز شد») بالای صفحه، محو و سریع نمایش داده می‌شوند
- آیکن سینی سیستم (کنار ساعت ویندوز/مک) با منوی نمایش، اتصال/قطع و خروج؛ بستن پنجره، برنامه را در سینی نگه می‌دارد
- سرورهایی که پورت TCP آن‌ها جواب نمی‌دهد (مثل بعضی XHTTP/QUIC) دیگر حذف نمی‌شوند و تست واقعی می‌شوند

- ویجت شیشه‌ای سرعت (شبیه cFosSpeed) پایین سمت راست صفحه در ویندوز: سرعت دانلود/آپلود با نوار، پینگ و تعداد اتصال‌ها، مستقل از VPN

- اتصال هوشمند (الهام‌گرفته از Hiddify): در حالت اتوماتیک ۵ سرور برتر کنار هم آماده می‌مانند و اگر یکی کند یا قطع شود، بدون قطع اتصال عوض می‌شود
- ساب‌ها را می‌شود بست/باز کرد (لیست کشویی)؛ نام ساب‌های هم‌نام جدا می‌شود
- اصلاح نمایش مصرف اشتراک در برخی گوشی‌ها؛ ردیف‌های اطلاعات حساب دیگر «n/a» نشان نمی‌دهند

- کارت سرورها فشرده‌تر شد (فونت و فاصله‌ها کوچک‌تر) تا سرورهای بیشتری در صفحه جا شود؛ پینگ بدون کادر نمایش داده می‌شود

- پینگ مثل Hiddify: زمان واقعی یک درخواست HTTP از داخل سرور (نه فقط اتصال TCP)، با چند آدرس تست؛ در انتخاب خودکار، آخرین سرور متصل‌شده تا وقتی دیگری واضح سریع‌تر نباشد حفظ می‌شود

- تعویض سریع سرور خراب: اگر داده می‌رود ولی چیزی برنمی‌گردد، بعد از چند ثانیه یک بررسی سریع انجام می‌شود و در حالت اتوماتیک به سرور بعدیِ آماده می‌رود (سرور خراب ۱۰ دقیقه کنار می‌ماند)

- اتصال هوشمند «سبک پایدار»: روی همان سرور می‌ماند و فقط وقتی خراب شد به بهترین سرور آماده می‌رود، بدون جابه‌جایی مدام بین سرورهای هم‌سرعت (قابل تغییر در تنظیمات)

- تست سرعت سریع مثل Hiddify: همه‌ی سرورها هم‌زمان و داخل یک هسته‌ی موقت تست می‌شوند و نتیجه‌ی هر کدام همان لحظه می‌آید؛ انتخاب خودکار از همین اعداد استفاده می‌کند، پس همیشه سریع‌ترین سرور را وصل می‌کند

- تست و انتخاب خودکار دوباره بر پایه‌ی پینگ TCP (همان عددی که در لیست دیده می‌شود)؛ همراه اول ترجیحاً سرورهای شماره ۱ و ایرانسل و وای‌فای/ADSL ترجیحاً شماره ۲
- سرورهای فعال و آماده‌ی اتصال هوشمند با برچسب «آماده» و فهرست زیر دکمه‌ی اتصال نشان داده می‌شوند
- با زدن «اتوماتیک» وقتی وصل هستید، برنامه خودش قطع می‌کند و با بهترین سرور دوباره وصل می‌شود

- ویجت سرعت ویندوز: شیشه‌ای واقعی (محو‌شدگی پس‌زمینه)، انیمیشن نرم نوارها، تک‌نمونه؛ با بستن پنجره برنامه نمی‌بندد و فقط وقتی برنامه از حافظه حذف شود می‌رود
- زدن «اتوماتیک» بعد از انتخاب دستی، دوباره سرورها را بر اساس پینگ انتخاب می‌کند (سرور دستی دیگر قفل نمی‌شود)

- دکمه‌ی شناور وصل و قطع در همه‌ی صفحه‌ها (بالای نوار پایین) تا هر لحظه بتوانید وصل یا قطع کنید

- رفع باگ: تست پینگ ممکن بود آدرس IPv6 سرور را بگیرد و روی شبکه‌های بدون IPv6 سرور سالم را «n/a» نشان دهد؛ حالا اول IPv4 را امتحان می‌کند

- کدخوانی QR: خطای دقیق دوربین نشان داده می‌شود و دکمه‌ی تلاش دوباره دارد؛ بیلد بدون فشرده‌سازی R8 تا مشکل دوربین در بعضی گوشی‌ها رفع شود
- پشتیبانی از کانفیگ‌های JSON پنل (همان چیزی که Happ می‌گیرد) برای ساب‌های خودمان، با برچسب «| JSON»
- با هر بار زدن اتصال ساب به‌روز می‌شود (دستی یا اتوماتیک)؛ تست اتوماتیک نتیجه‌ی هر سرور را داخل لیست نشان می‌دهد و لیست را مرتب می‌کند
- ترجیح اپراتور قوی‌تر: همراه اول ← سرورهای ۱، ایرانسل و وای‌فای/ADSL ← سرورهای ۲ (حدود ۹۵٪)
- ویندوز: ویجت سرعت شیشه‌ای جدید (WPF)، جلوگیری از هنگ و ثبت خطا در فایل به‌جای بسته شدن برنامه

**English**
- Always the newest Xray core (shown in Settings and on the home screen)
- Windows (installer + portable) and macOS (dmg) versions
- Happ-style server test: every result appears the moment it is measured and the list re-orders with an animation
- Tapping a server switches to manual mode and connects at once; the last connected server is remembered
- The subscription refreshes on every app open, every connect and every hour; subscriptions and custom configs are shown separately
- Reads filtered subscription links (DNS-over-HTTPS, fallback-url and moved-permanently-to headers)
- Shows the connection type (Hamrah-e-Aval, Irancell, Rightel, Wi-Fi and the provider)
- More protocols: Hysteria2, WireGuard, SOCKS, XHTTP and more; system apps in per-app proxy
- Flags for every country (also on Windows and macOS); QR scan and create; text rendering fixes for different phones
- Short messages (like "subscription updated") appear at the top, fade and disappear quickly
- System-tray icon (next to the clock on Windows/macOS) with Show, Connect/Disconnect and Quit; closing the window keeps the app in the tray
- Servers whose TCP port is silent (some XHTTP/QUIC ones) are no longer dropped; they get a real test instead
- Glass-style speed widget (like cFosSpeed) at the bottom-right of the screen on Windows: download/upload bars, ping and connection count, independent of the VPN
- Smart connection (inspired by Hiddify): in automatic mode the 5 best servers stay ready side by side and are swapped without a break when one slows down or dies
- Subscription sections can be folded; same-named subscriptions are told apart
- Fixed the usage card missing on some phones; account-info rows no longer show "n/a"
- Server cards are more compact so more servers fit on the screen; the ping is shown without a pill
- Ping like Hiddify: the real time of an HTTP request through the server (not just a TCP connect), with several test URLs; in automatic mode the last connected server is kept unless another one is clearly faster
- Fast failover: when data goes out but nothing comes back, a quick check runs after a few seconds and automatic mode moves to the next ready server (the bad server is avoided for 10 minutes)
- Smart connection "stable style": stays on the same server and moves to the best ready one only when it dies, with no hopping between servers of similar speed (can be changed in Settings)
- Fast Hiddify-style test: all servers are measured in parallel inside one temporary core and each result appears at once; automatic mode uses the same numbers, so it always connects to the fastest server
- Test and automatic choice are TCP-based again (the same number the list shows); Hamrah-e-Aval prefers servers ending in 1, Irancell and Wi-Fi/ADSL prefer servers ending in 2
- The active and ready servers of the smart connection are shown with a "Ready" tag and a list under the connect button
- Tapping "Automatic" while connected now disconnects and reconnects to the best server by itself
- Windows speed widget: real glass (blurred background), smooth bar animation, single instance; it stays when the window is closed and goes only when the app is removed from memory
- Pressing "Automatic" after a manual choice picks by ping again (the manual server is no longer pinned)
- A floating connect/disconnect button on every page (above the tab bar) so you can connect or disconnect at any moment
- Fixed: the ping test could take the server's IPv6 address and show a healthy server as "n/a" on networks without IPv6; IPv4 is now tried first
- QR scanner shows the exact camera error and has a retry button; the build skips R8 shrinking to avoid camera problems on some phones
- Panel JSON configs (what Happ receives) are supported for our own subscriptions, tagged "| JSON"
- The subscription refreshes every time you press connect (manual or automatic); the automatic test shows every server's result in the list and sorts it
- Stronger operator preference: Hamrah-e-Aval -> servers ending in 1, Irancell and Wi-Fi/ADSL -> servers ending in 2 (about 95 %)
- Windows: new glass speed widget (WPF), no more hangs, and errors are logged instead of closing the app

