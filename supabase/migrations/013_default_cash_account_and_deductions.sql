-- ============================================================================
-- PocketYaar — Default Cash Account & Cash Balance Deductions Everywhere
-- ============================================================================

-- 1. Backfill a default "Cash" account for every existing user without one
INSERT INTO public.personal_accounts (user_id, name, account_type, currency, balance_minor)
SELECT p.id, 'Cash', 'cash', COALESCE(p.default_currency, 'PKR'), 0
FROM public.profiles p
WHERE NOT EXISTS (
  SELECT 1 FROM public.personal_accounts pa
  WHERE pa.user_id = p.id AND pa.account_type = 'cash' AND pa.is_archived = false
);

-- 2. Auto-create a default "Cash" account whenever a new profile is created
CREATE OR REPLACE FUNCTION public.create_default_cash_account()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.personal_accounts (user_id, name, account_type, currency, balance_minor)
  SELECT NEW.id, 'Cash', 'cash', COALESCE(NEW.default_currency, 'PKR'), 0
  WHERE NOT EXISTS (
    SELECT 1 FROM public.personal_accounts
    WHERE user_id = NEW.id AND account_type = 'cash' AND is_archived = false
  );
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_create_default_cash_account ON public.profiles;
CREATE TRIGGER trg_create_default_cash_account
  AFTER INSERT ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.create_default_cash_account();

-- 3. Update record_personal_transaction:
--    - Expenses (including Cash) ALWAYS deduct from selected account (or default Cash account)
--    - Cash Withdrawal deducts from source bank/wallet AND credits Cash account
CREATE OR REPLACE FUNCTION public.record_personal_transaction(
  p_account_id UUID DEFAULT NULL,
  p_tx_type TEXT DEFAULT 'expense',
  p_amount_minor BIGINT DEFAULT 0,
  p_title TEXT DEFAULT '',
  p_category_id UUID DEFAULT NULL,
  p_transfer_account_id UUID DEFAULT NULL,
  p_source TEXT DEFAULT '',
  p_payment_method TEXT DEFAULT 'cash',
  p_note TEXT DEFAULT '',
  p_tx_date DATE DEFAULT CURRENT_DATE,
  p_linked_group_expense_id UUID DEFAULT NULL,
  p_recipient_name TEXT DEFAULT '',
  p_income_kind TEXT DEFAULT 'extra'
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  uid UUID := auth.uid();
  effective_account_id UUID := p_account_id;
  cash_account_id UUID;
  new_id UUID;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF p_amount_minor <= 0 THEN
    RAISE EXCEPTION 'Amount must be positive';
  END IF;

  -- Find or auto-create user's Cash account if needed
  SELECT id INTO cash_account_id
  FROM public.personal_accounts
  WHERE user_id = uid AND account_type = 'cash' AND is_archived = false
  ORDER BY created_at ASC
  LIMIT 1;

  IF cash_account_id IS NULL THEN
    INSERT INTO public.personal_accounts (user_id, name, account_type, currency, balance_minor)
    VALUES (uid, 'Cash', 'cash', 'PKR', 0)
    RETURNING id INTO cash_account_id;
  END IF;

  IF p_tx_type = 'income' THEN
    IF effective_account_id IS NULL OR NOT EXISTS (
      SELECT 1 FROM public.personal_accounts WHERE id = effective_account_id AND user_id = uid
    ) THEN
      RAISE EXCEPTION 'Select an account to receive income';
    END IF;
    UPDATE public.personal_accounts
    SET balance_minor = balance_minor + p_amount_minor
    WHERE id = effective_account_id;

  ELSIF p_tx_type = 'expense' THEN
    -- If no account passed (e.g. legacy cash), default to user's Cash account
    IF effective_account_id IS NULL THEN
      effective_account_id := cash_account_id;
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.personal_accounts WHERE id = effective_account_id AND user_id = uid
    ) THEN
      RAISE EXCEPTION 'Account not found';
    END IF;
    UPDATE public.personal_accounts
    SET balance_minor = balance_minor - p_amount_minor
    WHERE id = effective_account_id;

  ELSIF p_tx_type = 'cash_withdrawal' THEN
    IF effective_account_id IS NULL OR NOT EXISTS (
      SELECT 1 FROM public.personal_accounts WHERE id = effective_account_id AND user_id = uid
    ) THEN
      RAISE EXCEPTION 'Select an account to withdraw cash from';
    END IF;
    UPDATE public.personal_accounts
    SET balance_minor = balance_minor - p_amount_minor
    WHERE id = effective_account_id;

    -- Credit user's Cash account when withdrawing cash
    IF effective_account_id <> cash_account_id THEN
      UPDATE public.personal_accounts
      SET balance_minor = balance_minor + p_amount_minor
      WHERE id = cash_account_id;
      p_transfer_account_id := cash_account_id;
    END IF;

  ELSIF p_tx_type = 'transfer' THEN
    IF effective_account_id IS NULL OR NOT EXISTS (
      SELECT 1 FROM public.personal_accounts WHERE id = effective_account_id AND user_id = uid
    ) THEN
      RAISE EXCEPTION 'Select a source account for transfer';
    END IF;
    IF p_transfer_account_id IS NOT NULL AND p_transfer_account_id <> effective_account_id THEN
      IF NOT EXISTS (
        SELECT 1 FROM public.personal_accounts WHERE id = p_transfer_account_id AND user_id = uid
      ) THEN
        RAISE EXCEPTION 'Destination account not found';
      END IF;
      UPDATE public.personal_accounts
      SET balance_minor = balance_minor + p_amount_minor
      WHERE id = p_transfer_account_id;
    END IF;
    UPDATE public.personal_accounts
    SET balance_minor = balance_minor - p_amount_minor
    WHERE id = effective_account_id;

  ELSIF p_tx_type = 'group_payment' THEN
    IF effective_account_id IS NULL THEN
      effective_account_id := cash_account_id;
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.personal_accounts WHERE id = effective_account_id AND user_id = uid
    ) THEN
      RAISE EXCEPTION 'Account not found';
    END IF;
    UPDATE public.personal_accounts
    SET balance_minor = balance_minor - p_amount_minor
    WHERE id = effective_account_id;

  ELSIF p_tx_type = 'reimbursement' THEN
    IF effective_account_id IS NULL THEN
      effective_account_id := cash_account_id;
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.personal_accounts WHERE id = effective_account_id AND user_id = uid
    ) THEN
      RAISE EXCEPTION 'Account not found';
    END IF;
    UPDATE public.personal_accounts
    SET balance_minor = balance_minor + p_amount_minor
    WHERE id = effective_account_id;

  ELSE
    RAISE EXCEPTION 'Unsupported transaction type: %', p_tx_type;
  END IF;

  INSERT INTO public.personal_transactions (
    user_id, account_id, transfer_account_id, category_id, tx_type,
    amount_minor, title, source, payment_method, note, tx_date,
    linked_group_expense_id, recipient_name, income_kind
  )
  VALUES (
    uid,
    effective_account_id,
    p_transfer_account_id,
    p_category_id,
    p_tx_type,
    p_amount_minor,
    trim(p_title),
    COALESCE(trim(p_source), ''),
    COALESCE(p_payment_method, 'cash'),
    COALESCE(trim(p_note), ''),
    COALESCE(p_tx_date, CURRENT_DATE),
    p_linked_group_expense_id,
    COALESCE(trim(p_recipient_name), ''),
    COALESCE(p_income_kind, 'extra')
  )
  RETURNING id INTO new_id;

  RETURN new_id;
END;
$$;

-- 4. Update update_personal_transaction so Cash expenses also deduct from selected/Cash account
CREATE OR REPLACE FUNCTION public.update_personal_transaction(
  p_tx_id UUID,
  p_account_id UUID DEFAULT NULL,
  p_tx_type TEXT DEFAULT 'expense',
  p_amount_minor BIGINT DEFAULT 0,
  p_title TEXT DEFAULT '',
  p_category_id UUID DEFAULT NULL,
  p_source TEXT DEFAULT '',
  p_payment_method TEXT DEFAULT 'cash',
  p_note TEXT DEFAULT '',
  p_recipient_name TEXT DEFAULT '',
  p_income_kind TEXT DEFAULT 'extra',
  p_tx_date DATE DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  uid UUID := auth.uid();
  old_tx RECORD;
  effective_account_id UUID := p_account_id;
  cash_account_id UUID;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF p_amount_minor <= 0 THEN
    RAISE EXCEPTION 'Amount must be positive';
  END IF;

  SELECT * INTO old_tx FROM public.personal_transactions
  WHERE id = p_tx_id AND user_id = uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Transaction not found';
  END IF;

  -- Reverse old account impact
  IF old_tx.account_id IS NOT NULL THEN
    IF old_tx.tx_type IN ('expense', 'transfer', 'cash_withdrawal', 'group_payment') THEN
      UPDATE public.personal_accounts
      SET balance_minor = balance_minor + old_tx.amount_minor
      WHERE id = old_tx.account_id AND user_id = uid;
    ELSIF old_tx.tx_type IN ('income', 'reimbursement') THEN
      UPDATE public.personal_accounts
      SET balance_minor = balance_minor - old_tx.amount_minor
      WHERE id = old_tx.account_id AND user_id = uid;
    END IF;
  END IF;

  IF old_tx.transfer_account_id IS NOT NULL AND old_tx.tx_type IN ('transfer', 'cash_withdrawal') THEN
    UPDATE public.personal_accounts
    SET balance_minor = balance_minor - old_tx.amount_minor
    WHERE id = old_tx.transfer_account_id AND user_id = uid;
  END IF;

  SELECT id INTO cash_account_id
  FROM public.personal_accounts
  WHERE user_id = uid AND account_type = 'cash' AND is_archived = false
  ORDER BY created_at ASC
  LIMIT 1;

  IF effective_account_id IS NULL AND p_tx_type IN ('expense', 'group_payment', 'reimbursement') THEN
    effective_account_id := cash_account_id;
  END IF;

  IF p_tx_type = 'income' AND effective_account_id IS NULL THEN
    RAISE EXCEPTION 'Select an account to receive income';
  END IF;

  IF effective_account_id IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.personal_accounts WHERE id = effective_account_id AND user_id = uid
    ) THEN
      RAISE EXCEPTION 'Account not found';
    END IF;

    IF p_tx_type IN ('expense', 'transfer', 'cash_withdrawal', 'group_payment') THEN
      UPDATE public.personal_accounts
      SET balance_minor = balance_minor - p_amount_minor
      WHERE id = effective_account_id AND user_id = uid;
    ELSIF p_tx_type IN ('income', 'reimbursement') THEN
      UPDATE public.personal_accounts
      SET balance_minor = balance_minor + p_amount_minor
      WHERE id = effective_account_id AND user_id = uid;
    END IF;
  END IF;

  UPDATE public.personal_transactions
  SET
    account_id = effective_account_id,
    category_id = p_category_id,
    tx_type = p_tx_type,
    amount_minor = p_amount_minor,
    title = trim(p_title),
    source = COALESCE(trim(p_source), ''),
    payment_method = COALESCE(p_payment_method, 'cash'),
    note = COALESCE(trim(p_note), ''),
    recipient_name = COALESCE(trim(p_recipient_name), ''),
    income_kind = COALESCE(p_income_kind, 'extra'),
    tx_date = COALESCE(p_tx_date, tx_date)
  WHERE id = p_tx_id AND user_id = uid;
END;
$$;
