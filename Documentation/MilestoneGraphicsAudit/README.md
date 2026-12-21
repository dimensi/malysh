# Аудит графики празднования вех

Реальные кадры из запущенных приложений (`MilestoneDemo` и основной `Malysh` в симуляторе) и экспортированного годового фильма.

## Сравнение с утверждёнными Preview

- [compare-all-13.jpg](compare-all-13.jpg) — 13 строк: фактический кадр приложения слева, `Milestones/Preview` слева справа.
- [compare-large-month07.jpg](compare-large-month07.jpg) — крупно 7 месяцев (объёмные кубики, 4 тени, коврик).
- [compare-large-month08.jpg](compare-large-month08.jpg) — крупно 8 месяцев (мяч и тени).
- [compare-large-month11.jpg](compare-large-month11.jpg) — крупно 11 месяцев (мишка с тележкой и обе тени).
- [compare-large-month12.jpg](compare-large-month12.jpg) — крупно 12 месяцев (подиум, гирлянда, корона, подарок, торт, свеча с огоньком).

Фоновая заливка на кадрах приложения отличается от Preview тоном: это существующий фон экрана итогов (`background` с текущей прозрачностью и градиентом темы), а не слой иллюстрации. Огонёк свечи в 12 месяцах рисует приложение по README, поэтому в статическом Preview его нет.

## Основное приложение

- [main-app-today-month12.jpg](main-app-today-month12.jpg) — карточка «Сегодня» с обновлённой открыткой 12 месяцев.
- [main-app-collection.jpg](main-app-collection.jpg) — коллекция достижений.
- [main-app-detail-month12.jpg](main-app-detail-month12.jpg) — деталь 12 месяцев.
- [main-app-summary-month07.jpg](main-app-summary-month07.jpg) — итоги 7 месяцев в основном приложении.
- [cloud-fix-month07.jpg](cloud-fix-month07.jpg) — исправленные облака: зеркальные плитки на всю ширину экрана, без обрезки по краям иллюстрации.
- [main-app-postcard-month12.jpg](main-app-postcard-month12.jpg) — открытка 12 месяцев (новый торт и огонёк над фитилём).

## Анимации, тени и годовой фильм

- [shadows-animation.jpg](shadows-animation.jpg) — начало / середина / итог для 7, 8, 11 и 12 месяцев из экспортированного MP4.
- [year-film-months.jpg](year-film-months.jpg) — все 12 месяцев в экспортированном годовом фильме.

Полноразмерные материалы и видео лежат локально в `Artifacts/MilestoneGraphicsAudit/` (каталог игнорируется Git):
`comparison/`, `app-frames/`, `main-app/`, `anim-film/`, `reduce-motion/`, `video/year-film.mp4`.

## Проверки

- `MilestoneCelebration` package tests: 23/23.
- `MalyshUITests/MilestoneUITests/testTodayCelebrationCollectionDetailAndPostcard` — passed.
- `MalyshUITests/MilestoneUITests/testYearVideoExportCancelAndShare` — passed; экспорт 50 с, 1080×1920, 30 fps, H.264 + AAC.
- `MalyshTests/MilestonePostcardTests` — 2/2 passed.
- SwiftFormat (app и package) — 0 изменений, SwiftLint — 0 нарушений.
- В собранном `.app`: 123 PNG в `MilestoneAnimation` (21 `Birthday` не менялись), состав совпадает с `Resources/MilestoneAnimation`, лишних превью/исходников нет.
- Reduce Motion: кадры `Artifacts/MilestoneGraphicsAudit/reduce-motion/` показывают итоговое состояние без промежуточной анимации.
