# WoW Forever — помічник з крафту й аукціону для Claude Code

Скіл для [Claude Code](https://claude.com/claude-code). Він знає про WoW Forever, бачить твій інвентар і рецепти через аддон CraftAdvisor і цін на аукціоні. На основі цього він радить, що вигідно крафтити, скільки штук і що докупити.

## Що потрібно

- Windows і встановлений WoW Forever
- [Claude Code](https://claude.com/claude-code)
- аддон **TradeSkillMaster (або Auctionator)** з CurseForge, обов'язково (достатньо одного)
- гра на EU, аукціонний дім 113: щогодинні ціни для нього скіл бере з хмари, без заходу в гру й без жодних ключів

## Встановлення

1. У Claude Code виконай дві команди:
   ```
   /plugin marketplace add tyriekfv/Wow-forever-AH
   /plugin install wow-forever@wow-forever
   ```
   Потім перезапусти Claude Code, щоб скіл підхопився.
2. Попроси Claude Code «налаштуй wow-forever». Він запустить налаштування сам і спитає тебе хіба що шлях до гри, якщо не знайде його. Скрипт:
   - знайде гру (або спитає шлях до папки `_forever_`);
   - встановить аддон **CraftAdvisor** у гру;
   - створить `%USERPROFILE%\wow-forever-ah\` з `settings.json` і `profile.md`;
   - один раз завантажить ціни аукціону з хмари (кілька секунд).
3. Запусти гру. Якщо гра вже була відкрита, перезапусти клієнт, щоб з'явився новий аддон. Біля мінікарти з'явиться кругла кнопка CraftAdvisor (з монетами). Клік по ній відкриває вікно аддона: кнопки сканування, стан даних і налаштування. Те саме вікно відкриває команда `/ca`.
4. У вікні аддона є три кнопки сканування:
   - **Scan market** — повний знімок аукціону (не частіше ніж раз на 15 хв);
   - **Scan professions** — зчитує рецепти всіх професій персонажа;
   - **Refresh my items** — живі ціни лише твоїх предметів (твої лоти, вироби й реагенти твоїх рецептів), без 15-хвилинного ліміту, приблизно 2 с на предмет. Зручно перед крафтом чи виставленням. Повторне натискання зупиняє.

   Після сканування натисни **Reload**, щоб дані записалися на диск. Повтори на кожному персонажі з професіями.
5. Щоб швидко спитати «що зараз краще скрафтити?», запусти `%USERPROFILE%\wow-forever-ah\craft.cmd` подвійним кліком. Відкриється Claude Code на моделі Sonnet (вона швидша й дешевша за Opus) одразу з цим питанням. Після відповіді можна ставити уточнення в тому ж вікні, а `/exit` закриває його.

Файли плагіна лежать у `%USERPROFILE%\.claude\plugins\cache\...`, і шлях змінюється з кожною версією. Тому скрипти простіше запускати через Claude: він знає, де вони.

## Звичайний цикл

Ціни аукціону Claude сам підтягує з хмари перед кожним аналізом, нічого запускати у фоні не треба. Кнопку **Scan professions** натискай, коли вивчив нові рецепти або змінився інвентар. **Scan market** у грі потрібна лише тоді, коли хочеш ціни просто зараз (хмара оновлюється раз на годину) або імена продавців.

## Користування

Відкрий Claude Code і просто запитай: «що мені крафтити?», «проаналізуй ринок шкіри», «як прокачати шкірництво до 150 найдешевше?», «який рецепт купити, щоб дешевше качати професію?». Для прокачки Claude будує маршрут: які відомі рецепти крафтити на яких рівнях і які нові варто вивчити (у тренера, у вендора або викрійку з аукціону), скільки це коштуватиме і де їх узяти (вендор з ім'ям, зоною й фракцією, тренер або викрійка з аукціону). Каталог рецептів скіл збирає сам із публічних даних. Рецепти, реагенти, кольори прокачки й викрійки беруться з таблиць клієнта гри (wago.tools). Рівень, на якому тренер навчає рецепту, береться з CraftLib і Recipe Registry, а хто продає викрійки — з QuestieDB. Каталог перебудовується сам, коли оновилася гра; першого разу йому потрібен інтернет на кілька секунд. Ціну навчання в тренера ці джерела не знають. Перевірені в грі ціни можна дописати в `skills\wow-forever\data\trainer-overrides.json`.
Claude сам прочитає дані й завантажить свіжі ціни.

**Чи це реально продається?** Порівнюючи погодинні знімки аукціону лот за лотом, скіл оцінює, що було куплено, а що скасовано чи прострочено, і за якою ціною насправді продавалось. Питай: «чи продається Dark Leather Tunic?». Хмара збирає ці дані цілодобово.
**Твій журнал аукціону:** CraftAdvisor записує, що ти виставив, скасував і купив, а також що забрав з пошти. Продажі й прострочені лоти він бере з листів аукціону, коли ти відкриваєш скриньку. Він лише спостерігає за твоїми діями й нічого не робить сам. Питай: «що я продав за тиждень і почім?», «покажи мій журнал аукціону».

## Швидкі запити до бази аукціону

Claude користується ними сам, але їх можна запускати й вручну (спитай Claude, де лежить папка скіла):
```
powershell -ExecutionPolicy Bypass -File "<папка скіла>\scripts\query\ah.ps1" price "Light Leather"
```
Команди: `find`, `price`, `history`, `lots`, `sales`, `movers`, `deals`, `top`. Без аргументів скрипт виводить довідку.

## Where prices come from

Prices come from **TradeSkillMaster** in game: market value, historical value, minimum buyout and disenchant value. CraftAdvisor saves them on every Save + Reload. Depth and every price tier come from CraftAdvisor's **Scan market**. The cloud price feed is off.

## Trading at the auction house

Open the AH: the **CraftAdvisor Trade** panel appears next to it.

1. **Scan:** a TSM scan, then CraftAdvisor **Scan market**. Deals are found automatically: snipes, disenchant buys (if you know Disenchant) and items cheaper than a merchant pays.
2. Save + Reload and ask Claude for a plan. Claude decides everything (what to post, buy out, vendor); then `/reload`. The plan joins the queue.
3. **Press Next (or your bound key) once per action.** Every press does one thing (buy, post or cancel) after checking the live listing against the step's price limit. WoW allows only one AH action per click; the addon never acts by itself.
   Nothing is ever undercut: items are posted at the market price. If others list below market, they are bought out first when reselling them at market pays and fits your gold; otherwise your items go up at market anyway. Claude's plans are checked against your gold so they can always be completed in full.
4. Bought items arrive by mail. At the mailbox press **Collect all** (under the mail window); come back, and their post steps continue. At a merchant press **Sell junk + vendor items**: it sells grey items and what the plan or the deals marked for the merchant, only when that pays. Disenchant with the panel's Disenchant button.

Bind a key: Key Bindings → AddOns → CraftAdvisor. Gold earned and spent is tracked in game; `/ca gold` shows today, and Claude's `gold.ps1` shows the full report.

## Налаштування

`%USERPROFILE%\wow-forever-ah\settings.json`:

| Параметр | Що задає |
|---|---|
| `wowPath` | папка `_forever_` |
| `keepItems` | item ids Claude's plans never sell or post (things you use yourself) |
| `faction` | `H` або `A` (необов'язково): маршрут прокачки не пропонує вендорів іншої фракції |
| `cloud` | звідки брати ціни аукціону (див. вище) |
| `historyDailyDays` | скільки зберігати історію цін зі сканів у грі |
| `gameScanDays` | скільки днів зберігати повні копії сканів, зроблених у грі (історія цін з них зберігається довше) |

Налаштування самого аддона змінюються в грі, у вікні CraftAdvisor (кнопка біля мінікарти або `/ca`):
- **Save seller names in market scans** — зберігати імена продавців (за замовчуванням вимкнено);
- **Market scans kept until Reload** — скільки останніх сканів аддон тримає у своєму файлі (1–3). Після кожного Reload скрипти копіюють кожен скан в окремий файл у `%USERPROFILE%\wow-forever-ah\data\game-scans\`, тож історія не губиться, а файл аддона лишається малим.

## Оновлення скіла

У Claude Code виконай `/plugin marketplace update wow-forever` і перезапусти його. Потім попроси Claude «онови аддон» (це `setup.cmd -AddonOnly`) і в грі набери `/reload`. Після оновлення до 2.0.0 вікно `ah-watch` більше не потрібне: закрий його, а ярлик `ah-watch.cmd` налаштування прибере саме.
Твої налаштування, профіль і дані лежать окремо, в `%USERPROFILE%\wow-forever-ah\`, тож оновлення їх не зачіпає.

## Безпека й правила гри

- Аддон нічого не робить на аукціоні сам. Він лише читає дані, коли ти натискаєш кнопку. Автоматичні покупки й виставлення лотів заборонені правилами гри, і їх тут немає.
- Імена продавців за замовчуванням не зберігаються. Якщо хочеш бачити, хто що продає, відкрий вікно CraftAdvisor і постав галочку **Save seller names in market scans**. Вона подіє з наступного Scan market.
- Скілу не потрібні жодні ключі чи паролі. Якщо в тебе лишився файл `%USERPROFILE%\.bnet-api.json` від старої версії, його можна видалити.
