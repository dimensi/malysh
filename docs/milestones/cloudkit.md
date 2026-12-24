# Core Data и CloudKit: вехи первого года

V7 добавляет `MilestoneRecord` и обратную связь `BabyRecord.milestones`. Миграция V6 → V7 использует существующую настройку lightweight migration обоих SQLite stores, не создаёт вехи и не читает историю. Новый record хранится в том же физическом store, что и профиль ребёнка. Удаление профиля каскадно удаляет его вехи; обычный экспорт и импорт дневника эти строки не переносят.

Ожидаемое дополнение зеркала: `CD_MilestoneRecord` с `CD_babyID` (`STRING`, `QUERYABLE SORTABLE`), `CD_kind` (`STRING`, `QUERYABLE SORTABLE SEARCHABLE`), `CD_payload` (`BYTES`), `CD_generatedAt` (`TIMESTAMP`) и `CD_baby` (`STRING`). `payload` содержит целиком версионируемый снимок. To-many связь не создаёт поле CKDB. Без CloudKit unique constraints: клиент выбирает один снимок по [контракту](integration-contract.md#3-shared-core-data-repository), writer удаляет остальные при следующей сверке.

Фоновый репозиторий не подписывается на CloudKit. Готовность начального импорта проверяется по завершённому успешному событию импорта для физического store через `NSPersistentCloudKitContainerEventRequest`. Пока такого события нет, автоматика сохраняет preliminary и не читает данные заново для уже сохранённого preliminary с тем же окном. Для обычного локального режима CloudKit-событие не нужно. Аварийное открытие тех же файлов без CloudKit (`Persistence.milestoneCloudFallback`) не подтверждает начальный импорт: private store не создаёт complete, а shared store без подтверждённого доступа недоступен. Read-only не записывает снимки.

`Malysh.milestones` — отдельный автор транзакций. `DiaryReader` продвигает курсор через них и не считает импорт `MilestoneRecord` событием ухода. Заметки не входят в снимки; персональные отметки просмотра и предложения уведомления хранятся только локально.

## Гейт схемы и выпуск

В Release вехи включены без аргументов запуска. `bash Scripts/cloudkit-schema.sh check-model` офлайн сверяет модель со снимком `CloudKit/development.ckdb`, в котором уже есть `CD_MilestoneRecord`. Наличие V7 в снимке не подтверждает её развёртывание в Production. Не редактировать CKDB вручную и не ослаблять гейт.

Перед выпуском выполнить `verify-production` по [штатной инструкции](../../Documentation/CloudKitSchema.md). Если Production ещё не содержит V7, вручную перенести схему через CloudKit Console и повторить проверку.

Офлайн-проверка не подтверждает реальный импорт и разделение прав между участниками. На двух устройствах проверить один и тот же снимок в private/shared stores, параллельную генерацию и дедупликацию после импорта, read-only, отзыв доступа и удаление дневника. Живые изменения схемы не входят в эту реализацию.
