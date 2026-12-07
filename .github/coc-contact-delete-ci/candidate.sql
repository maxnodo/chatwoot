\set ON_ERROR_STOP on
DO $test$
BEGIN
  IF (SELECT count(*) FROM public.contacts) <> 3
    OR (SELECT count(*) FROM public.nodo_coc_recurring_news_schedules) <> 3
    OR (SELECT count(*) FROM public.nodo_coc_recurring_news_runs) <> 6
    OR (SELECT count(*) FROM public.nodo_coc_recurring_news_events) <> 3
    OR (SELECT count(*) FROM public.nodo_coc_news_sent_articles) <> 3 THEN
    RAISE EXCEPTION 'La aplicación de la migración alteró filas existentes';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_constraint WHERE conrelid='public.nodo_coc_recurring_news_schedules'::regclass
                 AND conname='nodo_coc_recurring_news_schedules_contact_id_fkey' AND confdeltype='c' AND convalidated) THEN
    RAISE EXCEPTION 'No se validó la nueva clave del contacto';
  END IF;
END $test$;
BEGIN;
DELETE FROM public.contacts WHERE id=501;
DO $test$
BEGIN
  IF EXISTS(SELECT FROM public.nodo_coc_recurring_news_schedules WHERE id=801)
    OR EXISTS(SELECT FROM public.nodo_coc_recurring_news_runs WHERE schedule_id=801)
    OR EXISTS(SELECT FROM public.nodo_coc_recurring_news_events WHERE schedule_id=801)
    OR EXISTS(SELECT FROM public.nodo_coc_news_sent_articles WHERE schedule_id=801) THEN
    RAISE EXCEPTION 'Quedaron dependencias de la programación eliminada';
  END IF;
END $test$;
ROLLBACK;
DO $test$
BEGIN
  IF (SELECT count(*) FROM public.contacts WHERE id=501) <> 1
    OR (SELECT count(*) FROM public.nodo_coc_recurring_news_runs WHERE schedule_id=801) <> 2
    OR (SELECT count(*) FROM public.nodo_coc_recurring_news_events WHERE schedule_id=801) <> 1
    OR (SELECT count(*) FROM public.nodo_coc_news_sent_articles WHERE schedule_id=801) <> 1 THEN
    RAISE EXCEPTION 'Una reversión no restauró íntegro el conjunto';
  END IF;
  RAISE NOTICE 'El rollback restauró contacto, programación, ejecuciones, eventos y artículos en la misma transacción.';
END $test$;
DELETE FROM public.contacts WHERE id=501;
DO $test$
DECLARE n bigint; blocker text;
BEGIN
  IF EXISTS(SELECT FROM public.contacts WHERE id=501)
    OR EXISTS(SELECT FROM public.nodo_coc_recurring_news_schedules WHERE id=801)
    OR EXISTS(SELECT FROM public.nodo_coc_recurring_news_runs WHERE schedule_id=801)
    OR EXISTS(SELECT FROM public.nodo_coc_recurring_news_events WHERE schedule_id=801)
    OR EXISTS(SELECT FROM public.nodo_coc_news_sent_articles WHERE schedule_id=801) THEN
    RAISE EXCEPTION 'Borrado incompleto';
  END IF;
  FOREACH n IN ARRAY ARRAY[802,803] LOOP
    IF (SELECT count(*) FROM public.nodo_coc_recurring_news_schedules WHERE id=n) <> 1
      OR (SELECT count(*) FROM public.nodo_coc_recurring_news_runs WHERE schedule_id=n) <> 2
      OR (SELECT count(*) FROM public.nodo_coc_recurring_news_events WHERE schedule_id=n) <> 1
      OR (SELECT count(*) FROM public.nodo_coc_news_sent_articles WHERE schedule_id=n) <> 1 THEN
      RAISE EXCEPTION 'Filas del control ajeno alteradas (%)', n;
    END IF;
  END LOOP;
  BEGIN
    DELETE FROM public.contact_inboxes WHERE id=602;
    RAISE EXCEPTION 'Se relajó el bloqueo del contact_inbox';
  EXCEPTION WHEN foreign_key_violation THEN
    GET STACKED DIAGNOSTICS blocker = CONSTRAINT_NAME;
    IF blocker <> 'nodo_coc_recurring_news_schedules_contact_inbox_id_fkey' THEN RAISE; END IF;
  END;
  RAISE NOTICE 'El contacto de prueba se eliminó con todas sus dependencias. Se conservaron los testigos de su cuenta y de la otra y la restricción de contact_inbox.';
END $test$;
