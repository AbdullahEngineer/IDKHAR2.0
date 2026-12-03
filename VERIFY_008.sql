select
  r.id,
  c.name as commitment_name,
  c.provider,
  r.month_idx,
  r.reminder_hours,
  r.scheduled_for at time zone 'Asia/Riyadh' as scheduled_saudi_time,
  r.status
from public.commitment_reminders r
join public.commitments c on c.id = r.commitment_id
order by r.scheduled_for asc;
