BEGIN;

SET LOCAL lock_timeout = '3s';

-- Deleting a recipient removes that recipient's schedule and its deliveries,
-- the same behavior already used when deleting the scheduled conversation.
ALTER TABLE public.nodo_coc_recurring_news_schedules
  DROP CONSTRAINT nodo_coc_recurring_news_schedules_contact_id_fkey,
  ADD CONSTRAINT nodo_coc_recurring_news_schedules_contact_id_fkey
    FOREIGN KEY (contact_id) REFERENCES public.contacts (id) ON DELETE CASCADE;

COMMIT;
