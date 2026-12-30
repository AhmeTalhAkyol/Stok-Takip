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
security definer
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
security definer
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

create or replace function public.apply_sale_item_delta()
returns trigger
language plpgsql
security definer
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
security definer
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
security definer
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

create table if not exists public.app_settings (
  key text primary key,
  value text not null,
  updated_at timestamptz not null default now()
);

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

-- Özel şema (PostgREST'e kapalı) ve kullanıcı rolleri tablosu:
create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated;

create table if not exists public.user_roles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique,
  role text not null default 'pending' check (role in ('pending', 'cashier', 'admin', 'owner')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists idx_user_roles_role on public.user_roles(role);

create or replace function private.current_user_role()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select role
    from public.user_roles
   where user_id = (select auth.uid())
   limit 1;
$$;

revoke all on function private.current_user_role() from public, anon;
grant execute on function private.current_user_role() to authenticated;

create or replace function private.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_username text;
  v_role text := 'pending';
begin
  v_username := lower(trim(coalesce(
    nullif(new.raw_user_meta_data->>'username', ''),
    split_part(coalesce(new.email, ''), '@', 1)
  )));
  if v_username = '' then
    v_username := left(new.id::text, 8);
  end if;

  if v_username = 'ahmet' and not exists (
    select 1 from public.user_roles where role = 'owner'
  ) then
    v_role := 'owner';
  end if;

  insert into public.user_roles (user_id, username, role)
  values (new.id, v_username, v_role)
  on conflict (user_id) do nothing;

  return new;
end;
$$;

revoke all on function private.handle_new_user() from public, anon, authenticated;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
after insert on auth.users
for each row execute function private.handle_new_user();

create or replace function private.guard_user_roles_update()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  new.user_id := old.user_id;
  new.username := old.username;
  new.created_at := old.created_at;
  new.updated_at := now();
  return new;
end;
$$;

revoke all on function private.guard_user_roles_update() from public, anon;
grant execute on function private.guard_user_roles_update() to authenticated;

drop trigger if exists trg_user_roles_guard on public.user_roles;
create trigger trg_user_roles_guard
before update on public.user_roles
for each row execute function private.guard_user_roles_update();

revoke all on function public.apply_stock_entry_delta() from public, anon, authenticated;
revoke all on function public.apply_receipt_delete_delta() from public, anon, authenticated;
revoke all on function public.apply_sale_item_delta() from public, anon, authenticated;
revoke all on function public.apply_sale_cancel_delta() from public, anon, authenticated;
revoke all on function public.apply_stock_adjustment_delta() from public, anon, authenticated;

-- Veritabanını yanlışlıkla veya API üzerinden silinmekten koru:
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
revoke insert, delete, truncate on public.user_roles from anon, authenticated;

-- Tüm tablolarda RLS aktif:
alter table public.user_roles enable row level security;
alter table public.products enable row level security;
alter table public.receipts enable row level security;
alter table public.stock_entries enable row level security;
alter table public.sales enable row level security;
alter table public.sale_items enable row level security;
alter table public.stock_adjustments enable row level security;
alter table public.app_settings enable row level security;
alter table public.expenses enable row level security;

-- user_roles: owner adminlere hiç görünmez; admin/owner diğer kullanıcılara rol verebilir
drop policy if exists "user_roles_select" on public.user_roles;
create policy "user_roles_select" on public.user_roles
  for select to authenticated
  using (
    user_id = (select auth.uid())
    or (select private.current_user_role()) = 'owner'
    or ((select private.current_user_role()) = 'admin' and role <> 'owner')
  );

drop policy if exists "user_roles_update" on public.user_roles;
create policy "user_roles_update" on public.user_roles
  for update to authenticated
  using (
    user_id <> (select auth.uid())
    and role <> 'owner'
    and (select private.current_user_role()) in ('owner', 'admin')
  )
  with check (
    user_id <> (select auth.uid())
    and role in ('pending', 'cashier', 'admin')
    and (select private.current_user_role()) in ('owner', 'admin')
  );

-- products: kasiyer okur; admin/owner okur ve yazar (stok satış trigger'ı ile güncellenir)
drop policy if exists "products_select" on public.products;
create policy "products_select" on public.products
  for select to authenticated
  using ((select private.current_user_role()) in ('owner', 'admin', 'cashier'));
drop policy if exists "products_insert" on public.products;
create policy "products_insert" on public.products
  for insert to authenticated
  with check ((select private.current_user_role()) in ('owner', 'admin'));
drop policy if exists "products_update" on public.products;
create policy "products_update" on public.products
  for update to authenticated
  using ((select private.current_user_role()) in ('owner', 'admin'))
  with check ((select private.current_user_role()) in ('owner', 'admin'));

-- sales & sale_items: kasiyer, admin ve owner okuyup yazabilir
drop policy if exists "sales_select" on public.sales;
create policy "sales_select" on public.sales
  for select to authenticated
  using ((select private.current_user_role()) in ('owner', 'admin', 'cashier'));
drop policy if exists "sales_insert" on public.sales;
create policy "sales_insert" on public.sales
  for insert to authenticated
  with check ((select private.current_user_role()) in ('owner', 'admin', 'cashier'));
drop policy if exists "sales_update" on public.sales;
create policy "sales_update" on public.sales
  for update to authenticated
  using ((select private.current_user_role()) in ('owner', 'admin', 'cashier'))
  with check ((select private.current_user_role()) in ('owner', 'admin', 'cashier'));

drop policy if exists "sale_items_select" on public.sale_items;
create policy "sale_items_select" on public.sale_items
  for select to authenticated
  using ((select private.current_user_role()) in ('owner', 'admin', 'cashier'));
drop policy if exists "sale_items_insert" on public.sale_items;
create policy "sale_items_insert" on public.sale_items
  for insert to authenticated
  with check ((select private.current_user_role()) in ('owner', 'admin', 'cashier'));
drop policy if exists "sale_items_update" on public.sale_items;
create policy "sale_items_update" on public.sale_items
  for update to authenticated
  using ((select private.current_user_role()) in ('owner', 'admin', 'cashier'))
  with check ((select private.current_user_role()) in ('owner', 'admin', 'cashier'));

-- Yalnızca admin ve owner erişebilen tablolar:
drop policy if exists "receipts_select" on public.receipts;
create policy "receipts_select" on public.receipts
  for select to authenticated using ((select private.current_user_role()) in ('owner', 'admin'));
drop policy if exists "receipts_insert" on public.receipts;
create policy "receipts_insert" on public.receipts
  for insert to authenticated with check ((select private.current_user_role()) in ('owner', 'admin'));
drop policy if exists "receipts_update" on public.receipts;
create policy "receipts_update" on public.receipts
  for update to authenticated
  using ((select private.current_user_role()) in ('owner', 'admin'))
  with check ((select private.current_user_role()) in ('owner', 'admin'));

drop policy if exists "stock_entries_select" on public.stock_entries;
create policy "stock_entries_select" on public.stock_entries
  for select to authenticated using ((select private.current_user_role()) in ('owner', 'admin'));
drop policy if exists "stock_entries_insert" on public.stock_entries;
create policy "stock_entries_insert" on public.stock_entries
  for insert to authenticated with check ((select private.current_user_role()) in ('owner', 'admin'));
drop policy if exists "stock_entries_update" on public.stock_entries;
create policy "stock_entries_update" on public.stock_entries
  for update to authenticated
  using ((select private.current_user_role()) in ('owner', 'admin'))
  with check ((select private.current_user_role()) in ('owner', 'admin'));

drop policy if exists "stock_adjustments_select" on public.stock_adjustments;
create policy "stock_adjustments_select" on public.stock_adjustments
  for select to authenticated using ((select private.current_user_role()) in ('owner', 'admin'));
drop policy if exists "stock_adjustments_insert" on public.stock_adjustments;
create policy "stock_adjustments_insert" on public.stock_adjustments
  for insert to authenticated with check ((select private.current_user_role()) in ('owner', 'admin'));
drop policy if exists "stock_adjustments_update" on public.stock_adjustments;
create policy "stock_adjustments_update" on public.stock_adjustments
  for update to authenticated
  using ((select private.current_user_role()) in ('owner', 'admin'))
  with check ((select private.current_user_role()) in ('owner', 'admin'));

drop policy if exists "expenses_select" on public.expenses;
create policy "expenses_select" on public.expenses
  for select to authenticated using ((select private.current_user_role()) in ('owner', 'admin'));
drop policy if exists "expenses_insert" on public.expenses;
create policy "expenses_insert" on public.expenses
  for insert to authenticated with check ((select private.current_user_role()) in ('owner', 'admin'));
drop policy if exists "expenses_update" on public.expenses;
create policy "expenses_update" on public.expenses
  for update to authenticated
  using ((select private.current_user_role()) in ('owner', 'admin'))
  with check ((select private.current_user_role()) in ('owner', 'admin'));

drop policy if exists "app_settings_select" on public.app_settings;
create policy "app_settings_select" on public.app_settings
  for select to authenticated using ((select private.current_user_role()) in ('owner', 'admin'));
drop policy if exists "app_settings_insert" on public.app_settings;
create policy "app_settings_insert" on public.app_settings
  for insert to authenticated with check ((select private.current_user_role()) in ('owner', 'admin'));
drop policy if exists "app_settings_update" on public.app_settings;
create policy "app_settings_update" on public.app_settings
  for update to authenticated
  using ((select private.current_user_role()) in ('owner', 'admin'))
  with check ((select private.current_user_role()) in ('owner', 'admin'));
