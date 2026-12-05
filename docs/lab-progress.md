# Лабораторные 5-8: архив первого этапа

Этот снимок описывает состояние до слияния PR № 20. Затем PR № 20 был одобрен и слит, полный pipeline прошёл, откат выполнен за 8,99 с, опубликован v1.0.0. Хронология последующего инцидента и актуальные результаты: [issue № 23](https://github.com/BERKLNJ/DevOps/issues/23). Целевой итоговый релиз после исправления: v1.1.0.

Все предоставленные задания и методички недель 9-15 прочитаны. Ответы: [lab-answers.md](lab-answers.md).

## CI/CD и защита main

- [PR № 20](https://github.com/BERKLNJ/DevOps/pull/20): workflow отката, диагностика, message из лабы 5, PromQL и панели Grafana.
- В активном ruleset `main` теперь обязателен статус `test` от GitHub Actions. Существующие PR и одно одобрение сохранены.
- Намеренно сломан `Create_DuplicateName_ReturnsConflict`: [красный запуск](https://github.com/BERKLNJ/DevOps/actions/runs/47150044571), `Expected: OK`, `Actual: Conflict`; mergeable_state был blocked. Ошибка восстановлена последующим коммитом.
- [Следующий CI](https://github.com/BERKLNJ/DevOps/actions/runs/47150997847) прошёл с PostgreSQL. Локально также прошли 26/26 тестов с PostgreSQL и 26/26 с InMemory.
- Docker Desktop работает с Linux engine. Self-hosted runner зарегистрирован и проверен online/idle; `DB_PASSWORD` настроен.
- Полный новый `test -> image -> deploy` на main ещё не получен: PR ожидает обязательного Approve. Повтор старого запуска main GitHub отклонил, потому что он создан больше месяца назад.
- Локально запущен существующий образ `ghcr.io/berklnj/devops:sha-be152f1`; `/` подтвердил `version=sha-be152f1` и отсутствие нового message. Это исходная версия для последующего отката.

## Лаба 6: фактические эксперименты

| Сценарий | Состояние после действия | RestartCount | Подтверждение |
| --- | --- | --- | --- |
| 2 | running, healthy | 0 -> 0 | HTTP 500, Error, без die |
| 3 | running, starting | 0 -> 1 | die(exit=1), start |
| 4 | exited, unhealthy | 0 -> 0 | die(exit=1), restart=no |
| 5 | exited, unhealthy | 0 -> 0 | kill(signal=15), stop, die(exit=0) |
| 6 | running, starting | 0 -> 1 | oom, die(exit=137), start; после рестарта OOMKilled=false |
| 7 | running, healthy | 1 -> 1 | live=200, ready=503, tasks=500 |
| 8 | running, unhealthy | 0 -> 0 | healthcheck на отсутствующий endpoint; HTTP API продолжает отвечать |

Состояния `starting` сняты после восстановления readiness, до следующего успешного Docker HEALTHCHECK. Исходный compose.yaml восстановлен, итоговое состояние API healthy, readiness=200. Коды аварийных завершений взяты из событий die; текущий State.ExitCode работающего контейнера не подменяет историю.

`scripts/diag.ps1 demo-api-1` выполнен на реальном контейнере: статус/health, рестарты, лимит памяти и текущая статистика, 20 строк логов, die/oom за 15 минут. Полный inspect с переменными окружения не сохраняется.

## Лаба 7: метрики и алерты

Все targets Prometheus UP: demo-api, cadvisor, prometheus. Созданы 400 и 409 из методички, выполнены четыре запроса `monitoring/queries.promql`, сохранены реальные скриншоты. В dashboard с прежним uid demo-api проверены новые панели Tasks created per minute и Latency p95 by action.

Фактически наблюдавшееся время (Asia/Qyzylorda, UTC+5), точность опроса около 5 секунд:

| Сценарий | Начало | Pending | Firing |
| --- | --- | --- | --- |
| a. 5xx / ApiHighErrorRate | 21:31:21 | 21:31:56 | 21:32:27 |
| b. Задержка / ApiSlowRequests | 21:32:27 | 21:33:13 | 21:33:43 |
| c. Crash / ContainerRestarted | 21:33:43 | Нет for | 21:33:53 |
| d. Память / ContainerHighMemory | 21:38:44 | 21:39:01 | 21:39:17 |
| e. Остановка / ApiDown | 21:39:27 | 21:39:32 | 21:40:02 |

Перед сценарием d дождались снятия ContainerRestarted в 21:38:44. Память увеличивалась шагами по 20 MiB до >85%, затем подтверждены высокая память, OOM и ContainerRestarted в 21:39:27. После e API запущен и проверен healthy.

## Деплой и ручной откат

`deploy.ps1` принимает только опубликованный `sha-…`, проверяет ошибки Docker, readiness и версию, измеряет длительность и заполняет Job summary. Деплой и rollback имеют общую concurrency. Семь автономных проверок PowerShell используют подмены Docker/HTTP; они отдельно проверяют и отрицательные пути и не считаются доказательством реального деплоя.

После слияния: Actions -> rollback -> Run workflow -> main -> tag = предыдущий реальный sha-тег. Локальная форма:

```powershell
./scripts/deploy.ps1 -Image ghcr.io/berklnj/devops -Tag <существующий-sha-тег>
```

Переменные API_IMAGE/API_TAG после работы восстанавливаются. Для последующего обычного Compose выбранный образ нужно указать в .env/окружении. Откат образа не меняет исходники и не откатывает БД.

## Оставшиеся действия

1. Получить обязательное Approve PR № 20, затем провести merge и полный деплой main. Тесты и защита ветки должны оставаться включёнными.
2. Получить новый version и message через pipeline, выполнить измеренный откат на исходный sha-be152f1 и возврат актуальной версии; выпустить v1.0.0 и проверить теги GHCR.
3. Дополнить снимки для задания 9 (runner и блок merge). PDF по заданиям 11, 12, 13 подготовлены отдельно; по заданию 9 и части 2 лабы 7 имеются явно отмеченные черновики.
4. Провести лабу 8 после готовности pipeline: отдельный плохой PR с Task.Delay(1500, ct) в TaskService.ListAsync, обнаружение именно алертом, T0/T1/T2, откат, incident issue и скриншоты, Revert PR, постмортем и issues на действия, релиз v1.1.0. Эти события ещё не выполнялись и не выданы за готовые.

Онлайн-защита и одобрение другим участником требуют участия человека. Задания 10 и 15 пока не завершены.
