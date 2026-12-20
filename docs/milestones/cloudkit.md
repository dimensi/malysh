# Core Data и CloudKit: вехи первого года

V7 добавляет `MilestoneRecord` и обратную связь `BabyRecord.milestones`. Миграция V6 → V7 использует существующую настройку lightweight migration обоих SQLite stores, не создаёт вехи и не читает историю. Новый record хранится в том же физическом store, что и профиль ребёнка. Удаление профиля каскадно удаляет его вехи; обычный экспорт и импорт дневника эти строки не переносят.

Ожидаемое дополнение зеркала: `CD_MilestoneRecord` с `CD_babyID` (`STRING`, `QUERYABLE SORTABLE`), `CD_kind` (`STRING`, `QUERYABLE SORTABLE SEARCHABLE`), `CD_payload` (`BYTES`), `CD_generatedAt` (`TIMESTAMP`) и `CD_baby` (`STRING`). `payload` содержит целиком версионируемый снимок. To-many связь не создаёт поле CKDB. Без CloudKit unique constraints: клиент выбирает один снимок по [контракту](integration-contract.md#3-shared-core-data-repository), writer удаляет остальные при следующей сверке.

Фоновый репозиторий не подписывается на CloudKit. Готовность начального импорта проверяется по завершённому успешному событию импорта для физического store через `NSPersistentCloudKitContainerEventRequest`. Пока такого события нет, автоматика сохраняет preliminary и не читает данные заново для уже сохранённого preliminary с тем же окном. Для обычного локального режима CloudKit-событие не нужно. Аварийное открытие тех же файлов без CloudKit (`Persistence.milestoneCloudFallback`) не подтверждает начальный импорт: private store не создаёт complete, а shared store без подтверждённого доступа недоступен. Read-only не записывает снимки.

`Malysh.milestones` — отдельный автор транзакций. `DiaryReader` продвигает курсор через них и не считает импорт `MilestoneRecord` событием ухода. Заметки не входят в снимки; персональные отметки просмотра и предложения уведомления хранятся только локально.

## Гейт схемы и выпуск

`bash Scripts/cloudkit-schema.sh check-model` работает офлайн. Пока в `CloudKit/development.ckdb` нет V7, ожидается ошибка `Missing record type: CD_MilestoneRecord`. Не редактировать CKDB вручную и не ослаблять гейт.

Перед выпуском по [штатной инструкции](../../Documentation/CloudKitSchema.md):

1. Выполнить DEBUG-подготовку Development для V7 по [CloudKit.md](../../Documentation/CloudKit.md).
2. Запустить `prepare`, проверить отчёт и diff, взять `snapshot/development.ckdb` из успешного артефакта и сохранить проверенный снимок в Git.
3. Повторить офлайн `check-model`, затем вручную перенести схему в Production через CloudKit Console и выполнить `verify-production`.

Офлайн-проверка не подтверждает реальный импорт и разделение прав между участниками. На двух устройствах проверить один и тот же снимок в private/shared stores, параллельную генерацию и дедупликацию после импорта, read-only, отзыв доступа и удаление дневника. Живые изменения схемы не входят в эту реализацию.
