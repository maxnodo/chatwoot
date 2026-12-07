-- Synthetic fixture matching the two foreign keys of the sent-articles table.
CREATE TABLE public.nodo_coc_news_sent_articles (
  schedule_id bigint NOT NULL REFERENCES public.nodo_coc_recurring_news_schedules(id) ON DELETE CASCADE,
  article_id bigint NOT NULL,
  run_id uuid NOT NULL REFERENCES public.nodo_coc_recurring_news_runs(id),
  sent_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (schedule_id, article_id)
);
