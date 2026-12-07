\set ON_ERROR_STOP on
DO $test$
DECLARE blocker text;
BEGIN
  BEGIN
    DELETE FROM public.contacts WHERE id=501;
    RAISE EXCEPTION 'No se reprodujo el bloqueo de la base';
  EXCEPTION WHEN foreign_key_violation THEN
    GET STACKED DIAGNOSTICS blocker = CONSTRAINT_NAME;
    IF blocker <> 'nodo_coc_recurring_news_schedules_contact_id_fkey' THEN
      RAISE EXCEPTION 'Restricción inesperada (%)', blocker;
    END IF;
  END;
  IF (SELECT count(*) FROM public.contacts) <> 3 OR (SELECT count(*) FROM public.nodo_coc_recurring_news_schedules) <> 3 THEN
    RAISE EXCEPTION 'El intento fallido dejó datos parciales';
  END IF;
  RAISE NOTICE 'Reproducido SQLSTATE 23503 en %. Tres contactos y tres programaciones intactos.', blocker;
END $test$;
BEGIN;
DELETE FROM public.conversations WHERE id=701;
DO $test$
BEGIN
  IF EXISTS(SELECT FROM public.nodo_coc_recurring_news_schedules WHERE id=801)
    OR EXISTS(SELECT FROM public.nodo_coc_recurring_news_runs WHERE schedule_id=801)
    OR EXISTS(SELECT FROM public.nodo_coc_recurring_news_events WHERE schedule_id=801)
    OR EXISTS(SELECT FROM public.nodo_coc_news_sent_articles WHERE schedule_id=801)
    OR (SELECT count(*) FROM public.nodo_coc_news_sent_articles) <> 2 THEN
    RAISE EXCEPTION 'La regla preexistente de borrado por conversación incumple la integridad';
  END IF;
  RAISE NOTICE 'La conversación ya descarta su propia programación, ejecuciones, eventos y artículos. Se revierte esta prueba.';
END $test$;
ROLLBACK;
