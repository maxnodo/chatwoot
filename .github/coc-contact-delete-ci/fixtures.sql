INSERT INTO public.accounts VALUES (101), (202);
INSERT INTO public.captain_assistants VALUES (301), (302);
INSERT INTO public.inboxes VALUES (401), (402);
INSERT INTO public.contacts VALUES (501), (502), (503);
INSERT INTO public.contact_inboxes VALUES (601), (602), (603);
INSERT INTO public.conversations VALUES (701), (702), (703);

INSERT INTO public.nodo_coc_recurring_news_schedules
  (id,account_id,assistant_id,inbox_id,conversation_id,conversation_display_id,contact_id,contact_inbox_id,frequency,local_time,topic,next_run_at)
VALUES
  (801,101,301,401,701,71,501,601,'daily','08:00','Prueba A','2026-01-02T08:00:00Z'),
  (802,101,301,401,702,72,502,602,'daily','08:00','Prueba B','2026-01-02T08:00:00Z'),
  (803,202,302,402,703,73,503,603,'daily','08:00','Prueba C','2026-01-02T08:00:00Z');

INSERT INTO public.nodo_coc_recurring_news_runs (id,schedule_id,scheduled_for,status)
SELECT replace('00000000-0000-4000-8000-000000000XXX','XXX',id::text)::uuid,id,next_run_at - interval '1 day','delivered' FROM public.nodo_coc_recurring_news_schedules;
INSERT INTO public.nodo_coc_recurring_news_runs (schedule_id,scheduled_for,status)
SELECT id,next_run_at,'delivery_pending' FROM public.nodo_coc_recurring_news_schedules;
INSERT INTO public.nodo_coc_recurring_news_events (schedule_id,run_id,event_type)
SELECT schedule_id,id,'delivered' FROM public.nodo_coc_recurring_news_runs WHERE status='delivered';
INSERT INTO public.nodo_coc_news_sent_articles (schedule_id,article_id,run_id)
SELECT schedule_id,100000+schedule_id,id FROM public.nodo_coc_recurring_news_runs WHERE status='delivered';
