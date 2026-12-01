-- ============================================================================
-- PocketYaar — Support Date Editing on Group & Personal Transactions
-- ============================================================================

CREATE OR REPLACE FUNCTION public.update_group_expense(
  p_expense_id UUID,
  p_title TEXT,
  p_description TEXT,
  p_total_amount_minor BIGINT,
  p_category TEXT,
  p_split_method TEXT,
  p_payment_method TEXT,
  p_payers JSONB,
  p_participants JSONB,
  p_expense_date DATE DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  uid UUID := auth.uid();
  exp RECORD;
  u_role TEXT;
  editor_name TEXT;
  payers_sum BIGINT := 0;
  shares_sum BIGINT := 0;
  item JSONB;
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;

  SELECT * INTO exp FROM public.group_expenses
  WHERE id = p_expense_id AND is_deleted = false
  FOR UPDATE;

  IF NOT FOUND THEN RAISE EXCEPTION 'Expense not found'; END IF;

  u_role := public.get_group_role(exp.group_id, uid);
  IF exp.created_by <> uid AND u_role NOT IN ('owner', 'sub_admin') THEN
    RAISE EXCEPTION 'Only the creator or an admin can edit this expense';
  END IF;

  IF p_total_amount_minor <= 0 THEN RAISE EXCEPTION 'Total must be positive'; END IF;

  SELECT COALESCE(SUM((elem->>'paid_amount_minor')::BIGINT), 0)
  INTO payers_sum FROM jsonb_array_elements(p_payers) elem;
  IF payers_sum <> p_total_amount_minor THEN
    RAISE EXCEPTION 'Sum of payers must equal total';
  END IF;

  SELECT COALESCE(SUM((elem->>'share_amount_minor')::BIGINT), 0)
  INTO shares_sum FROM jsonb_array_elements(p_participants) elem;
  IF shares_sum <> p_total_amount_minor THEN
    RAISE EXCEPTION 'Sum of shares must equal total';
  END IF;

  IF u_role IN ('owner', 'sub_admin') THEN
    SELECT full_name INTO editor_name FROM public.profiles WHERE id = uid;
  END IF;

  UPDATE public.group_expenses
  SET
    title = trim(p_title),
    description = COALESCE(trim(p_description), ''),
    total_amount_minor = p_total_amount_minor,
    category = COALESCE(p_category, 'Other'),
    split_method = COALESCE(p_split_method, 'equal'),
    payment_method = COALESCE(p_payment_method, 'cash'),
    expense_date = COALESCE(p_expense_date, expense_date),
    edited_by = CASE WHEN u_role IN ('owner', 'sub_admin') THEN uid ELSE edited_by END,
    edited_by_name = CASE WHEN u_role IN ('owner', 'sub_admin') THEN editor_name ELSE edited_by_name END
  WHERE id = p_expense_id;

  DELETE FROM public.expense_payers WHERE expense_id = p_expense_id;
  DELETE FROM public.expense_participants WHERE expense_id = p_expense_id;

  FOR item IN SELECT * FROM jsonb_array_elements(p_payers) LOOP
    INSERT INTO public.expense_payers (expense_id, user_id, paid_amount_minor)
    VALUES (p_expense_id, (item->>'user_id')::UUID, (item->>'paid_amount_minor')::BIGINT);
  END LOOP;

  FOR item IN SELECT * FROM jsonb_array_elements(p_participants) LOOP
    INSERT INTO public.expense_participants (expense_id, user_id, share_amount_minor)
    VALUES (p_expense_id, (item->>'user_id')::UUID, (item->>'share_amount_minor')::BIGINT);
  END LOOP;

  INSERT INTO public.group_activity (group_id, actor_id, action_type, entity_id, metadata)
  VALUES (exp.group_id, uid, 'expense_edited', p_expense_id, jsonb_build_object('title', trim(p_title)));
END;
$$;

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
  effective_account_id UUID;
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

  effective_account_id := CASE
    WHEN p_tx_type = 'expense' AND COALESCE(p_payment_method, 'cash') = 'cash'
    THEN NULL
    ELSE p_account_id
  END;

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
