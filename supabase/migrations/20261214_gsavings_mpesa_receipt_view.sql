create or replace view public.member_transactions with (security_invoker=true) as
 select c.id,c.member_id,'contribution'::text transaction_type,c.amount,c.status,c.note description,c.created_at occurred_at,m.mpesa_receipt_number reference
 from public.contributions c left join public.mpesa_payments m on m.contribution_id=c.id and m.status='paid'
 union all
 select w.id,w.member_id,'withdrawal'::text,-w.amount,w.status,w.reason,coalesce(w.paid_at,w.created_at),w.payment_reference
 from public.withdrawal_requests w where w.status='paid'
 union all
 select r.id,r.member_id,'loan_repayment'::text,-r.amount_paid,case when r.amount_paid>=r.amount_due then 'paid' else 'partial' end,
 'Loan repayment instalment #'||r.installment_no,coalesce(r.paid_at,r.created_at),r.payment_reference
 from public.loan_repayments r where r.amount_paid>0;
grant select on public.member_transactions to authenticated;