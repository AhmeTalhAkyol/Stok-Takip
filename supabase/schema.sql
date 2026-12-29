-- Stok Takip - Supabase / PostgreSQL Şeması (Çoklu Cihaz / Çakışmasız Stok)
-- Supabase Dashboard > SQL Editor içine yapıştırıp çalıştırın.

create table if not exists public.products (
  barcode text primary key,
  name text not null,
  selling_price_kurus integer not null default 0 check (selling_price_kurus >= 0),
  purchase_price_kurus integer not null default 0 check (purchase_price_kurus >= 0),
  current_stock integer not null default 0,
  pack_size integer check (pack_size is null or pack_size > 0),
  vat_rate integer not null default 1 check (vat_rate in (0, 1, 10, 20)),
  is_weighted boolean not null default false,
  is_active boolean not null default true,
  updated_at timestamptz not null default now()
);

create table if not exists public.receipts (
  id uuid primary key,
  supplier_name text not null,
  receipt_no text,
  receipt_date timestamptz not null,
  total_amount_kurus integer not null check (total_amount_kurus >= 0),
  doc_type text not null default 'receipt' check (doc_type in ('receipt', 'invoice')),
  photo_url text,
  is_deleted boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists public.stock_entries (
  id uuid primary key,
  receipt_id uuid not null references public.receipts(id) on delete cascade,
  barcode text not null references public.products(barcode),
  quantity integer not null check (quantity > 0),
  unit_purchase_price_kurus integer not null check (unit_purchase_price_kurus >= 0),
  vat_rate integer not null default 1 check (vat_rate in (0, 1, 10, 20)),
  expiry_date date
);

create table if not exists public.sales (
  id uuid primary key,
  sale_date timestamptz not null,
  payment_method text not null check (payment_method in ('cash', 'card')),
  subtotal_kurus integer not null check (subtotal_kurus >= 0),
  final_total_kurus integer not null check (final_total_kurus >= 0),
  price_adjustment_kurus integer not null default 0,
  is_cancelled boolean not null default false,
  cancelled_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.sale_items (
  id uuid primary key,
  sale_id uuid not null references public.sales(id) on delete cascade,
  barcode text not null references public.products(barcode),
  quantity integer not null check (quantity > 0),
  is_weighted boolean not null default false,
  unit_price_kurus integer not null check (unit_price_kurus >= 0),
  line_total_kurus integer not null check (line_total_kurus >= 0),
  vat_rate integer not null default 1 check (vat_rate in (0, 1, 10, 20)),
  vat_kurus integer not null default 0 check (vat_kurus >= 0),
  returned_quantity integer not null default 0 check (returned_quantity >= 0 and returned_quantity <= quantity)
);

create table if not exists public.stock_adjustments (
  id uuid primary key,
  barcode text not null references public.products(barcode),
  delta integer not null check (delta <> 0),
  reason text not null default 'opening',
  created_at timestamptz not null default now()
);

-- Mevcut kurulumları güvenle güncellemek için yeni sütun ve kısıtlar
-- (indeks ve trigger tanımlamalarından önce çalışmalıdır):
alter table public.products add column if not exists purchase_price_kurus integer not null default 0 check (purchase_price_kurus >= 0);
alter table public.products add column if not exists vat_rate integer not null default 1;
alter table public.products add column if not exists is_weighted boolean not null default false;
alter table public.receipts add column if not exists doc_type text not null default 'receipt' check (doc_type in ('receipt', 'invoice'));
alter table public.receipts add column if not exists photo_url text;
alter table public.receipts add column if not exists is_deleted boolean not null default false;
alter table public.stock_entries add column if not exists vat_rate integer not null default 1;
alter table public.stock_entries add column if not exists expiry_date date;
alter table public.sales add column if not exists is_cancelled boolean not null default false;
alter table public.sales add column if not exists cancelled_at timestamptz;
alter table public.sale_items add column if not exists is_weighted boolean not null default false;
alter table public.sale_items add column if not exists vat_rate integer not null default 1;
alter table public.sale_items add column if not exists vat_kurus integer not null default 0 check (vat_kurus >= 0);
alter table public.sale_items add column if not exists returned_quantity integer not null default 0;

alter table public.products drop constraint if exists products_vat_rate_check;
alter table public.products add constraint products_vat_rate_check check (vat_rate in (0, 1, 10, 20));
alter table public.stock_entries drop constraint if exists stock_entries_vat_rate_check;
alter table public.stock_entries add constraint stock_entries_vat_rate_check check (vat_rate in (0, 1, 10, 20));
alter table public.sale_items drop constraint if exists sale_items_vat_rate_check;
alter table public.sale_items add constraint sale_items_vat_rate_check check (vat_rate in (0, 1, 10, 20));
alter table public.sale_items drop constraint if exists sale_items_returned_quantity_check;
alter table public.sale_items add constraint sale_items_returned_quantity_check check (returned_quantity >= 0 and returned_quantity <= quantity);

-- Eski sürümde iptal edilmiş satışların returned_quantity alanını trigger'dan önce doldur (stok çift eklenmesin):
drop trigger if exists trg_sale_items_delta on public.sale_items;
update public.sale_items
   set returned_quantity = quantity
 where sale_id in (select id from public.sales where is_cancelled = true)
   and returned_quantity < quantity;

create index if not exists idx_stock_entries_barcode on public.stock_entries(barcode);
create index if not exists idx_stock_entries_receipt on public.stock_entries(receipt_id);
create index if not exists idx_stock_entries_expiry on public.stock_entries(expiry_date) where expiry_date is not null;
create index if not exists idx_receipts_date on public.receipts(receipt_date desc);
create index if not exists idx_sales_date on public.sales(sale_date desc);
create index if not exists idx_sale_items_sale on public.sale_items(sale_id);
create index if not exists idx_sale_items_barcode on public.sale_items(barcode);
create index if not exists idx_stock_adjustments_barcode on public.stock_adjustments(barcode);

-- Çoklu cihazda stok çakışmasını önleyen trigger:
-- Her benzersiz (UUID) stock_entries satırı eklendiğinde stok atomik olarak artar.
-- Aynı UUID tekrar gönderilirse (ON CONFLICT DO NOTHING) trigger yeniden tetiklenmez.
create or replace function public.apply_stock_entry_delta()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_receipt_deleted boolean;
begin
  if (tg_op = 'INSERT') then
    select coalesce(is_deleted, false) into v_receipt_deleted
      from public.receipts
     where id = new.receipt_id;
    if not coalesce(v_receipt_deleted, false) then
      update public.products
         set current_stock = current_stock + new.quantity,
             updated_at = now()
       where barcode = new.barcode;
    end if;
    return new;
  elsif (tg_op = 'UPDATE') then
    select coalesce(is_deleted, false) into v_receipt_deleted
      from public.receipts
     where id = new.receipt_id;
    if coalesce(v_receipt_deleted, false) then
      return new;
    end if;
    if (old.barcode <> new.barcode) then
      update public.products
         set current_stock = current_stock - old.quantity,
             updated_at = now()
       where barcode = old.barcode;
      update public.products
         set current_stock = current_stock + new.quantity,
             updated_at = now()
       where barcode = new.barcode;
    elsif (new.quantity <> old.quantity) then
      update public.products
         set current_stock = current_stock + (new.quantity - old.quantity),
             updated_at = now()
       where barcode = new.barcode;
    end if;
    return new;
  elsif (tg_op = 'DELETE') then
    select coalesce(is_deleted, false) into v_receipt_deleted
      from public.receipts
     where id = old.receipt_id;
    if not coalesce(v_receipt_deleted, false) then
      update public.products
         set current_stock = current_stock - old.quantity,
             updated_at = now()
       where barcode = old.barcode;
    end if;
    return old;
  end if;
  return null;
end;
$$;

drop trigger if exists trg_stock_entries_delta on public.stock_entries;
create trigger trg_stock_entries_delta
after insert or update or delete on public.stock_entries
for each row execute function public.apply_stock_entry_delta();

-- Fiş/fatura silme (soft-delete): is_deleted false -> true olunca stokları geri düşer.
create or replace function public.apply_receipt_delete_delta()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if (old.is_deleted = false and new.is_deleted = true) then
    update public.products p
       set current_stock = p.current_stock - e.qty,
           updated_at = now()
      from (
        select barcode, sum(quantity)::integer as qty
          from public.stock_entries
         where receipt_id = new.id
         group by barcode
      ) e
     where p.barcode = e.barcode;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_receipts_delete_delta on public.receipts;
create trigger trg_receipts_delete_delta
after update of is_deleted on public.receipts
for each row execute function public.apply_receipt_delete_delta();

-- Not: Kapalı ekip/test kullanımında hızlı başlamak için RLS kapalı bırakılabilir;
-- üretime geçerken kendi Supabase Auth + RLS politikalarınızı eklemeniz önerilir.
create or replace function public.apply_sale_item_delta()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_old_net integer;
  v_new_net integer;
  v_delta integer;
begin
  if (tg_op = 'INSERT') then
    v_delta := new.quantity - new.returned_quantity;
    if v_delta <> 0 then
      update public.products
         set current_stock = current_stock - v_delta,
             updated_at = now()
       where barcode = new.barcode;
    end if;
    return new;
  elsif (tg_op = 'UPDATE') then
    v_old_net := old.quantity - old.returned_quantity;
    v_new_net := new.quantity - new.returned_quantity;
    if (old.barcode <> new.barcode) then
      if v_old_net <> 0 then
        update public.products
           set current_stock = current_stock + v_old_net,
               updated_at = now()
         where barcode = old.barcode;
      end if;
      if v_new_net <> 0 then
        update public.products
           set current_stock = current_stock - v_new_net,
               updated_at = now()
         where barcode = new.barcode;
      end if;
    else
      v_delta := new.returned_quantity - old.returned_quantity;
      if v_delta <> 0 then
        update public.products
           set current_stock = current_stock + v_delta,
               updated_at = now()
         where barcode = new.barcode;
      end if;
    end if;
    return new;
  elsif (tg_op = 'DELETE') then
    v_delta := old.quantity - old.returned_quantity;
    if v_delta <> 0 then
      update public.products
         set current_stock = current_stock + v_delta,
             updated_at = now()
       where barcode = old.barcode;
    end if;
    return old;
  end if;
  return null;
end;
$$;

drop trigger if exists trg_sale_items_delta on public.sale_items;
create trigger trg_sale_items_delta
after insert or update of returned_quantity, barcode or delete on public.sale_items
for each row execute function public.apply_sale_item_delta();

-- Satış iptal/iade (DELETE yerine soft-cancel): is_cancelled false -> true olunca
-- iade edilmemiş kalemleri returned_quantity = quantity yapar (stok trg_sale_items_delta ile geri eklenir).
create or replace function public.apply_sale_cancel_delta()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if (old.is_cancelled = false and new.is_cancelled = true) then
    update public.sale_items
       set returned_quantity = quantity
     where sale_id = new.id
       and returned_quantity < quantity;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_sales_cancel_delta on public.sales;
create trigger trg_sales_cancel_delta
after update of is_cancelled on public.sales
for each row execute function public.apply_sale_cancel_delta();

create or replace function public.apply_stock_adjustment_delta()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if (tg_op = 'INSERT') then
    update public.products
       set current_stock = current_stock + new.delta,
           updated_at = now()
     where barcode = new.barcode;
    return new;
  elsif (tg_op = 'UPDATE') then
    if (old.barcode <> new.barcode) then
      update public.products
         set current_stock = current_stock - old.delta,
             updated_at = now()
       where barcode = old.barcode;
      update public.products
         set current_stock = current_stock + new.delta,
             updated_at = now()
       where barcode = new.barcode;
    elsif (new.delta <> old.delta) then
      update public.products
         set current_stock = current_stock + (new.delta - old.delta),
             updated_at = now()
       where barcode = new.barcode;
    end if;
    return new;
  elsif (tg_op = 'DELETE') then
    update public.products
       set current_stock = current_stock - old.delta,
           updated_at = now()
     where barcode = old.barcode;
    return old;
  end if;
  return null;
end;
$$;

drop trigger if exists trg_stock_adjustments_delta on public.stock_adjustments;
create trigger trg_stock_adjustments_delta
after insert or update or delete on public.stock_adjustments
for each row execute function public.apply_stock_adjustment_delta();

alter table public.products disable row level security;
alter table public.receipts disable row level security;
alter table public.stock_entries disable row level security;
alter table public.sales disable row level security;
alter table public.sale_items disable row level security;
alter table public.stock_adjustments disable row level security;

create table if not exists public.app_settings (
  key text primary key,
  value text not null,
  updated_at timestamptz not null default now()
);
alter table public.app_settings disable row level security;

create table if not exists public.expenses (
  id uuid primary key,
  expense_date timestamptz not null,
  category text not null,
  amount_kurus integer not null check (amount_kurus >= 0),
  payment_method text not null default 'cash' check (payment_method in ('cash', 'card')),
  note text,
  is_deleted boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists idx_expenses_date on public.expenses(expense_date desc);
alter table public.expenses disable row level security;

-- Veritabanını yanlışlıkla veya API üzerinden silinmekten koru:
-- İstemci (anon/authenticated) ekleme, güncelleme ve okuma yapabilir; DELETE/TRUNCATE yasaktır.
revoke delete, truncate on
  public.products,
  public.receipts,
  public.stock_entries,
  public.sales,
  public.sale_items,
  public.stock_adjustments,
  public.app_settings,
  public.expenses
from anon, authenticated;
