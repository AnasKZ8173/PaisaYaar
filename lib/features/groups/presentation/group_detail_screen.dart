import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_icons.dart';
import '../../../core/constants/app_spacing.dart';
import '../../../core/services/proof_upload_service.dart';
import '../../../core/utils/error_formatter.dart';
import '../../../core/widgets/amount_text.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/app_confirm_dialog.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../auth/providers/auth_provider.dart';
import '../../chat/data/group_chat_repository.dart';
import '../../group_expenses/data/group_expense_repository.dart';
import '../../group_expenses/providers/group_expenses_provider.dart';
import '../../personal_finance/providers/personal_finance_provider.dart';
import '../../profile/providers/profile_provider.dart';
import '../../settlements/data/settlement_repository.dart';
import '../../settlements/providers/settlements_provider.dart';
import '../data/group_models.dart';
import '../data/group_repository.dart';
import '../providers/groups_provider.dart';

class GroupDetailScreen extends ConsumerStatefulWidget {
  const GroupDetailScreen({super.key, required this.groupId});

  final String groupId;

  @override
  ConsumerState<GroupDetailScreen> createState() => _GroupDetailScreenState();
}

class _GroupDetailScreenState extends ConsumerState<GroupDetailScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 5, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(groupMembersRealtimeSyncProvider(widget.groupId));
    ref.watch(groupSettingsRealtimeSyncProvider(widget.groupId));

    final groups = ref.watch(myGroupsProvider).valueOrNull ?? const [];
    final group = groups.where((g) => g.id == widget.groupId).firstOrNull;
    final members =
        ref.watch(groupMembersProvider(widget.groupId)).valueOrNull ?? const [];
    final settings =
        ref.watch(groupSettingsProvider(widget.groupId)).valueOrNull;
    final uid = ref.watch(currentUserProvider)?.id;
    final myMember = members.where((m) => m.userId == uid).firstOrNull;

    final canAddExpense = _canPerform(
      myMember?.role,
      settings?.whoCanAddExpense ?? 'all',
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(group?.name ?? 'Group'),
        actions: [
          if (canAddExpense)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: AppSpacing.md),
              child: FilledButton.icon(
                onPressed: () =>
                    context.push('/groups/${widget.groupId}/add-expense'),
                icon: const Icon(AppIcons.plusCircle, size: 16),
                label: const Text('Expense'),
              ),
            ),
        ],
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          tabs: const [
            Tab(text: 'Expenses'),
            Tab(text: 'Balances'),
            Tab(text: 'Chat'),
            Tab(text: 'Members'),
            Tab(text: 'Activity'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _ExpensesTab(
            groupId: widget.groupId,
            currency: group?.currency ?? 'PKR',
            members: members,
            currentUserId: uid ?? '',
            isAdmin: myMember?.isAdmin ?? false,
            canApprove: _canPerform(
              myMember?.role,
              settings?.whoCanApproveExpense ?? 'admins',
            ),
          ),
          _BalancesTab(
            groupId: widget.groupId,
            currency: group?.currency ?? 'PKR',
            members: members,
            currentUserId: uid ?? '',
          ),
          _ChatTab(
            groupId: widget.groupId,
            members: members,
            settings: settings,
            currentUserId: uid ?? '',
          ),
          _MembersAndSettingsTab(
            groupId: widget.groupId,
            group: group,
            members: members,
            settings: settings,
            currentUserId: uid ?? '',
          ),
          _ActivityTab(groupId: widget.groupId),
        ],
      ),
    );
  }

  bool _canPerform(String? role, String rule) {
    if (role == 'owner') return true;
    if (rule == 'all' && role != null) return true;
    if (rule == 'admins' && (role == 'owner' || role == 'sub_admin')) {
      return true;
    }
    return false;
  }
}

class _ExpensesTab extends ConsumerStatefulWidget {
  const _ExpensesTab({
    required this.groupId,
    required this.currency,
    required this.members,
    required this.currentUserId,
    required this.isAdmin,
    required this.canApprove,
  });

  final String groupId;
  final String currency;
  final List<GroupMemberModel> members;
  final String currentUserId;
  final bool isAdmin;
  final bool canApprove;

  @override
  ConsumerState<_ExpensesTab> createState() => _ExpensesTabState();
}

class _ExpensesTabState extends ConsumerState<_ExpensesTab> {
  final _scrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    if (_scrollCtrl.position.extentAfter < 220) {
      ref
          .read(paginatedGroupExpensesProvider(widget.groupId).notifier)
          .loadMore();
    }
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final expState = ref.watch(paginatedGroupExpensesProvider(widget.groupId));

    if (expState.isLoading && expState.items.isEmpty) {
      return const AppLoadingView();
    }
    if (expState.error != null && expState.items.isEmpty) {
      return AppErrorState(
        message: expState.error.toString(),
        onRetry: () => ref
            .read(paginatedGroupExpensesProvider(widget.groupId).notifier)
            .loadInitial(),
      );
    }

    if (expState.items.isEmpty) {
      return RefreshIndicator(
        onRefresh: () => ref
            .read(paginatedGroupExpensesProvider(widget.groupId).notifier)
            .loadInitial(),
        child: ListView(
          children: const [
            AppEmptyState(
              icon: AppIcons.wallet,
              title: 'No expenses yet',
              subtitle: 'Add an expense to start splitting with the group.',
            ),
          ],
        ),
      );
    }

    // Group loaded expenses by Month & Year (preserving descending order)
    final Map<String, List<dynamic>> monthGroups = {};
    final monthFmt = DateFormat('MMMM yyyy');
    final dayFmt = DateFormat('dd MMM yyyy');
    for (final exp in expState.items) {
      final key = monthFmt.format(exp.expenseDate);
      monthGroups.putIfAbsent(key, () => []).add(exp);
    }
    final monthEntries = monthGroups.entries.toList();

    return RefreshIndicator(
      onRefresh: () async {
        await ref
            .read(paginatedGroupExpensesProvider(widget.groupId).notifier)
            .loadInitial();
        ref.invalidate(groupExpensesProvider(widget.groupId));
      },
      child: ListView.builder(
        controller: _scrollCtrl,
        padding: const EdgeInsets.all(AppSpacing.lg),
        itemCount: monthEntries.length + 1,
        itemBuilder: (context, sectionIdx) {
          if (sectionIdx == monthEntries.length) {
            if (expState.isLoadingMore) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
                child: Center(
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              );
            }
            if (!expState.hasMore) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                child: Center(
                  child: Text(
                    'All expenses loaded',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              );
            }
            return const SizedBox(height: AppSpacing.xl);
          }

          final section = monthEntries[sectionIdx];
          final monthExpenses = section.value;
          final monthTotalMinor = monthExpenses.fold<int>(
            0,
            (sum, e) => sum + (e.totalAmountMinor as int),
          );

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Month & Year Section Header
              Padding(
                padding: EdgeInsets.only(
                  top: sectionIdx == 0 ? 0 : AppSpacing.md,
                  bottom: AppSpacing.sm,
                ),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.accentGreenSoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '${section.key} (${monthExpenses.length})',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                              color: AppColors.accentGreenDark,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      AmountText(
                        amountMinor: monthTotalMinor,
                        currencyCode: widget.currency,
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                              color: AppColors.accentGreenDark,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ],
                  ),
                ),
              ),
              ...monthExpenses.map((exp) {
                final payerNames = exp.payers.map((p) {
                  final m = widget.members
                      .where((x) => x.userId == p.userId)
                      .firstOrNull;
                  return m?.fullName ?? 'Member';
                }).join(', ');

                return Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.md),
                  child: AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Wrap(
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 8,
                                runSpacing: 4,
                                children: [
                                  Text(
                                    exp.title,
                                    style:
                                        Theme.of(context).textTheme.titleMedium,
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.lightSurfaceMuted,
                                      borderRadius: BorderRadius.circular(
                                        AppSpacing.pillRadius,
                                      ),
                                    ),
                                    child: Text(
                                      dayFmt.format(exp.expenseDate),
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(fontSize: 11),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: AppSpacing.xs),
                            AmountText(
                              amountMinor: exp.totalAmountMinor,
                              currencyCode: widget.currency,
                            ),
                            if (widget.isAdmin ||
                                exp.createdBy == widget.currentUserId)
                              PopupMenuButton<String>(
                                iconSize: 18,
                                onSelected: (action) async {
                                  if (action == 'edit') {
                                    await context.push(
                                      '/groups/${widget.groupId}/add-expense',
                                      extra: exp,
                                    );
                                  } else if (action == 'delete') {
                                    final ok = await AppConfirmDialog.show(
                                      context,
                                      title: 'Delete Expense',
                                      message:
                                          'Are you sure you want to delete "${exp.title}"? This cannot be undone if not yet settled.',
                                      confirmLabel: 'Delete',
                                      isDestructive: true,
                                    );
                                    if (!ok) return;
                                    try {
                                      await ref
                                          .read(groupExpenseRepositoryProvider)
                                          .deleteExpense(exp.id);
                                      await ref
                                          .read(
                                            paginatedGroupExpensesProvider(
                                              widget.groupId,
                                            ).notifier,
                                          )
                                          .loadInitial();
                                      ref.invalidate(
                                        groupExpensesProvider(widget.groupId),
                                      );
                                      ref.invalidate(
                                        groupActivityProvider(widget.groupId),
                                      );
                                      ref.invalidate(
                                        groupDashboardSummaryProvider,
                                      );
                                      ref.invalidate(personalAccountsProvider);
                                      ref.invalidate(
                                        myGroupExpenseSharesProvider,
                                      );
                                    } catch (e) {
                                      if (context.mounted) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              ErrorFormatter.friendly(e),
                                            ),
                                          ),
                                        );
                                      }
                                    }
                                  }
                                },
                                itemBuilder: (_) => [
                                  const PopupMenuItem(
                                    value: 'edit',
                                    child: Text('Edit'),
                                  ),
                                  if (widget.isAdmin)
                                    const PopupMenuItem(
                                      value: 'delete',
                                      child: Text(
                                        'Delete',
                                        style: TextStyle(
                                          color: AppColors.negativeRed,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          '${exp.category} • Paid by $payerNames • ${exp.participants.length} split',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        if (exp.editedByName != null &&
                            exp.editedByName!.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            'Edited by ${exp.editedByName}',
                            style:
                                Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: AppColors.accentGreenDark,
                                      fontStyle: FontStyle.italic,
                                    ),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.sm),
                        Row(
                          children: [
                            _StatusChip(status: exp.approvalStatus),
                            const Spacer(),
                            if (exp.isPending && widget.canApprove) ...[
                              TextButton(
                                onPressed: () async {
                                  await ref
                                      .read(groupExpenseRepositoryProvider)
                                      .decideExpense(
                                        expenseId: exp.id,
                                        decision: 'rejected',
                                      );
                                  await ref
                                      .read(
                                        paginatedGroupExpensesProvider(
                                          widget.groupId,
                                        ).notifier,
                                      )
                                      .loadInitial();
                                  ref.invalidate(
                                    groupExpensesProvider(widget.groupId),
                                  );
                                  ref.invalidate(
                                    groupActivityProvider(widget.groupId),
                                  );
                                },
                                child: const Text('Reject'),
                              ),
                              FilledButton(
                                onPressed: () async {
                                  await ref
                                      .read(groupExpenseRepositoryProvider)
                                      .decideExpense(
                                        expenseId: exp.id,
                                        decision: 'approved',
                                      );
                                  await ref
                                      .read(
                                        paginatedGroupExpensesProvider(
                                          widget.groupId,
                                        ).notifier,
                                      )
                                      .loadInitial();
                                  ref.invalidate(
                                    groupExpensesProvider(widget.groupId),
                                  );
                                  ref.invalidate(
                                    groupActivityProvider(widget.groupId),
                                  );
                                },
                                child: const Text('Approve'),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ],
          );
        },
      ),
    );
  }
}

class _BalancesTab extends ConsumerWidget {
  const _BalancesTab({
    required this.groupId,
    required this.currency,
    required this.members,
    required this.currentUserId,
  });

  final String groupId;
  final String currency;
  final List<GroupMemberModel> members;
  final String currentUserId;

  String _nameOf(String uid) =>
      members.where((m) => m.userId == uid).firstOrNull?.fullName ?? 'Member';

  Future<void> _openSettleDialog(
    BuildContext context,
    WidgetRef ref, {
    required String receiverId,
    required int suggestedMinor,
  }) async {
    final amountCtrl = TextEditingController(
      text: (suggestedMinor / 100).toStringAsFixed(0),
    );
    final refCtrl = TextEditingController();
    final accounts =
        ref.read(personalAccountsProvider).valueOrNull ?? const [];
    var method = 'bank';
    String? selectedAccountId = accounts.isNotEmpty ? accounts.first.id : null;
    var deductFromAccount = accounts.isNotEmpty;
    String? proofUrl;
    var uploadingProof = false;
    var saving = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text('Pay ${_nameOf(receiverId)}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: amountCtrl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: 'Amount ($currency)'),
                ),
                const SizedBox(height: AppSpacing.md),
                DropdownButtonFormField<String>(
                  initialValue: method,
                  decoration: const InputDecoration(
                    labelText: 'Payment method',
                  ),
                  items: const [
                    DropdownMenuItem(value: 'cash', child: Text('Cash')),
                    DropdownMenuItem(
                      value: 'bank',
                      child: Text('Bank Transfer'),
                    ),
                    DropdownMenuItem(
                      value: 'easypaisa',
                      child: Text('Easypaisa'),
                    ),
                    DropdownMenuItem(
                      value: 'jazzcash',
                      child: Text('JazzCash'),
                    ),
                    DropdownMenuItem(value: 'other', child: Text('Other')),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      setState(() {
                        method = v;
                        deductFromAccount = accounts.isNotEmpty;
                        if (v == 'cash') {
                          selectedAccountId = accounts
                                  .where((a) => a.accountType == 'cash')
                                  .firstOrNull
                                  ?.id ??
                              selectedAccountId;
                        } else {
                          selectedAccountId = accounts
                                  .where((a) => a.accountType != 'cash')
                                  .firstOrNull
                                  ?.id ??
                              selectedAccountId;
                        }
                      });
                    }
                  },
                ),
                if (accounts.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Deduct from personal account'),
                    value: deductFromAccount,
                    onChanged: (v) => setState(() => deductFromAccount = v),
                  ),
                  if (deductFromAccount)
                    DropdownButtonFormField<String>(
                      initialValue: selectedAccountId,
                      decoration: const InputDecoration(labelText: 'Account'),
                      items: accounts
                          .map(
                            (a) => DropdownMenuItem(
                              value: a.id,
                              child: Text(a.name),
                            ),
                          )
                          .toList(),
                      onChanged: (v) => setState(() => selectedAccountId = v),
                    ),
                ],
                const SizedBox(height: AppSpacing.sm),
                OutlinedButton.icon(
                  onPressed: uploadingProof
                      ? null
                      : () async {
                          setState(() => uploadingProof = true);
                          try {
                            final url = await ref
                                .read(proofUploadServiceProvider)
                                .pickAndUploadProof();
                            if (url != null) setState(() => proofUrl = url);
                          } finally {
                            if (ctx.mounted) {
                              setState(() => uploadingProof = false);
                            }
                          }
                        },
                  icon: const Icon(AppIcons.camera, size: 16),
                  label: Text(
                    uploadingProof
                        ? 'Uploading...'
                        : (proofUrl != null
                            ? 'Screenshot attached ✓'
                            : 'Upload payment screenshot'),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                TextField(
                  controller: refCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Reference / Note (optional)',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      final major = double.tryParse(amountCtrl.text.trim());
                      if (major == null || major <= 0) return;
                      final minor = (major * 100).round();
                      setState(() => saving = true);
                      try {
                        await ref
                            .read(settlementRepositoryProvider)
                            .submitSettlement(
                              groupId: groupId,
                              receiverId: receiverId,
                              amountMinor: minor,
                              paymentMethod: method,
                              reference: refCtrl.text,
                              proofUrl: proofUrl,
                              accountId:
                                  deductFromAccount ? selectedAccountId : null,
                            );
                        if (deductFromAccount && selectedAccountId != null) {
                          ref.invalidate(personalAccountsProvider);
                          ref.invalidate(personalTransactionsProvider);
                        }
                        ref.invalidate(groupSettlementsProvider(groupId));
                        ref.invalidate(groupActivityProvider(groupId));
                        ref.invalidate(groupDashboardSummaryProvider);
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      } finally {
                        if (ctx.mounted) setState(() => saving = false);
                      }
                    },
              child: const Text('Submit Payment'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final balancesAsync = ref.watch(groupBalancesProvider(groupId));
    final suggested = ref.watch(groupSuggestedSettlementsProvider(groupId));
    final settlementsAsync = ref.watch(groupSettlementsProvider(groupId));

    return balancesAsync.when(
      loading: () => const AppLoadingView(),
      error: (e, _) => AppErrorState(message: e.toString()),
      data: (balances) {
        return RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(groupExpensesProvider(groupId));
            ref.invalidate(groupSettlementsProvider(groupId));
            ref.invalidate(groupMembersProvider(groupId));
          },
          child: ListView(
            padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            Text(
              'Suggested Settlement Plan',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: AppSpacing.sm),
            if (suggested.isEmpty)
              const AppCard(
                child: Text('All group balances are settled!'),
              )
            else
              ...suggested.map(
                (s) => Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: AppCard(
                    backgroundColor: AppColors.accentGreenSoft,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${_nameOf(s.fromUserId)} pays ${_nameOf(s.toUserId)}',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        AmountText(
                          amountMinor: s.amountMinor,
                          currencyCode: currency,
                        ),
                        if (s.fromUserId == currentUserId) ...[
                          const SizedBox(width: AppSpacing.sm),
                          FilledButton(
                            onPressed: () => _openSettleDialog(
                              context,
                              ref,
                              receiverId: s.toUserId,
                              suggestedMinor: s.amountMinor,
                            ),
                            child: const Text('Settle'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Member Balances',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: AppSpacing.sm),
            ...balances.values.map(
              (b) => Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: AppCard(
                  child: Row(
                    children: [
                      UserAvatar(name: _nameOf(b.userId), radius: 18),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _nameOf(b.userId),
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            Text(
                              'Paid ${(b.totalPaidMinor / 100).toStringAsFixed(0)} • Share ${(b.totalShareMinor / 100).toStringAsFixed(0)}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      AmountText(
                        amountMinor: b.netBalanceMinor,
                        currencyCode: currency,
                        showSign: true,
                        colorBySign: true,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Settlement History',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: AppSpacing.sm),
            settlementsAsync.when(
              loading: () => const SizedBox.shrink(),
              error: (_, _) => const SizedBox.shrink(),
              data: (items) {
                if (items.isEmpty) {
                  return const AppCard(child: Text('No settlements recorded.'));
                }
                return Column(
                  children: items
                      .map(
                        (st) => Padding(
                          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                          child: AppCard(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${_nameOf(st.senderId)} → ${_nameOf(st.receiverId)}',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleSmall,
                                      ),
                                    ),
                                    AmountText(
                                      amountMinor: st.amountMinor,
                                      currencyCode: currency,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Row(
                                  children: [
                                    _StatusChip(status: st.status),
                                    const SizedBox(width: AppSpacing.sm),
                                    Text(
                                      st.paymentMethod.toUpperCase(),
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall,
                                    ),
                                    const Spacer(),
                                    if (st.isPending &&
                                        st.receiverId == currentUserId) ...[
                                      TextButton(
                                        onPressed: () async {
                                          await ref
                                              .read(
                                                settlementRepositoryProvider,
                                              )
                                              .decideSettlement(
                                                settlementId: st.id,
                                                decision: 'rejected',
                                              );
                                          ref.invalidate(
                                            groupSettlementsProvider(groupId),
                                          );
                                          ref.invalidate(
                                            groupActivityProvider(groupId),
                                          );
                                        },
                                        child: const Text('Reject'),
                                      ),
                                      FilledButton(
                                        onPressed: () async {
                                          await ref
                                              .read(
                                                settlementRepositoryProvider,
                                              )
                                              .decideSettlement(
                                                settlementId: st.id,
                                                decision: 'confirmed',
                                              );
                                          ref.invalidate(
                                            groupSettlementsProvider(groupId),
                                          );
                                          ref.invalidate(
                                            groupActivityProvider(groupId),
                                          );
                                        },
                                        child: const Text('Confirm'),
                                      ),
                                    ],
                                      if (st.proofUrl != null &&
                                          st.proofUrl!.isNotEmpty)
                                        TextButton(
                                          onPressed: () => showDialog<void>(
                                            context: context,
                                            builder: (ctx) => AlertDialog(
                                              title: const Text('Payment Proof'),
                                              content: Image.network(
                                                st.proofUrl!,
                                                fit: BoxFit.contain,
                                              ),
                                              actions: [
                                                TextButton(
                                                  onPressed: () =>
                                                      Navigator.of(ctx).pop(),
                                                  child: const Text('Close'),
                                                ),
                                              ],
                                            ),
                                          ),
                                          child: const Text('Proof'),
                                        ),
                                      if (st.isPending &&
                                          st.senderId == currentUserId)
                                      TextButton(
                                        onPressed: () async {
                                          await ref
                                              .read(
                                                settlementRepositoryProvider,
                                              )
                                              .decideSettlement(
                                                settlementId: st.id,
                                                decision: 'cancelled',
                                              );
                                          ref.invalidate(
                                            groupSettlementsProvider(groupId),
                                          );
                                        },
                                        child: const Text('Cancel'),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                      .toList(),
                );
              },
            ),
          ],
          ),
        );
      },
    );
  }
}

class _MembersAndSettingsTab extends ConsumerStatefulWidget {
  const _MembersAndSettingsTab({
    required this.groupId,
    required this.group,
    required this.members,
    required this.settings,
    required this.currentUserId,
  });

  final String groupId;
  final GroupModel? group;
  final List<GroupMemberModel> members;
  final GroupSettingsModel? settings;
  final String currentUserId;

  @override
  ConsumerState<_MembersAndSettingsTab> createState() =>
      _MembersAndSettingsTabState();
}

class _MembersAndSettingsTabState
    extends ConsumerState<_MembersAndSettingsTab> {
  String _inviteSearch = '';

  @override
  Widget build(BuildContext context) {
    final isOwner = widget.group?.ownerId == widget.currentUserId;
    final myMember = widget.members
        .where((m) => m.userId == widget.currentUserId)
        .firstOrNull;
    final canInvite = isOwner ||
        (myMember?.isAdmin ?? false) ||
        (widget.settings?.whoCanInvite == 'all');
    final searchAsync = ref.watch(publicUserSearchProvider(_inviteSearch));

    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        if (canInvite) ...[
          Text(
            'Invite by Unique ID',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: AppSpacing.sm),
          AppCard(
            child: Column(
              children: [
                TextField(
                  onChanged: (v) => setState(() => _inviteSearch = v),
                  decoration: const InputDecoration(
                    hintText: 'Enter exact public ID...',
                    prefixIcon: Icon(AppIcons.search, size: 18),
                  ),
                ),
                if (_inviteSearch.trim().length >= 4)
                  searchAsync.when(
                    loading: () => const Padding(
                      padding: EdgeInsets.all(AppSpacing.md),
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    error: (e, _) => Text(e.toString()),
                    data: (users) => Column(
                      children: users
                          .map(
                            (u) => ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: UserAvatar(
                                name: u.fullName,
                                imageUrl: u.avatarUrl,
                                radius: 16,
                              ),
                              title: Text(u.fullName),
                              subtitle: Text('@${u.publicId}'),
                              trailing: FilledButton(
                                onPressed: () async {
                                  await ref
                                      .read(groupRepositoryProvider)
                                      .inviteUser(
                                        groupId: widget.groupId,
                                        inviteeUserId: u.id,
                                      );
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('Invited @${u.publicId}'),
                                      ),
                                    );
                                  }
                                },
                                child: const Text('Invite'),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
        ],
        Text(
          'Members (${widget.members.length})',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: AppSpacing.sm),
        ...widget.members.map(
          (m) => Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: AppCard(
              child: Row(
                children: [
                  UserAvatar(
                    name: m.fullName,
                    imageUrl: m.avatarUrl,
                    radius: 18,
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          m.fullName,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        Text(
                          '@${m.publicId} • ${m.role.toUpperCase()}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (isOwner && m.userId != widget.currentUserId)
                    PopupMenuButton<String>(
                      onSelected: (action) async {
                        final repo = ref.read(groupRepositoryProvider);
                        if (action == 'sub_admin' || action == 'member') {
                          await repo.updateMemberRole(
                            groupId: widget.groupId,
                            userId: m.userId,
                            role: action,
                          );
                        } else if (action == 'remove') {
                          await repo.removeMember(
                            groupId: widget.groupId,
                            userId: m.userId,
                          );
                        }
                        ref.invalidate(groupMembersProvider(widget.groupId));
                      },
                      itemBuilder: (_) => [
                        if (m.role == 'member')
                          const PopupMenuItem(
                            value: 'sub_admin',
                            child: Text('Make Sub-admin'),
                          ),
                        if (m.role == 'sub_admin')
                          const PopupMenuItem(
                            value: 'member',
                            child: Text('Demote to Member'),
                          ),
                        const PopupMenuItem(
                          value: 'remove',
                          child: Text('Remove from group'),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
        if (isOwner && widget.settings != null) ...[
          const SizedBox(height: AppSpacing.lg),
          Text(
            'Group Settings & Permissions',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: AppSpacing.sm),
          AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                SwitchListTile(
                  title: const Text('Require expense approval'),
                  value: widget.settings!.requireExpenseApproval,
                  onChanged: (v) async {
                    await ref.read(groupRepositoryProvider).updateSettings(
                          widget.settings!.copyWith(requireExpenseApproval: v),
                        );
                    ref.invalidate(groupSettingsProvider(widget.groupId));
                  },
                ),
                const Divider(),
                SwitchListTile(
                  title: const Text('Auto-confirm settlements'),
                  value: widget.settings!.autoConfirmSettlements,
                  onChanged: (v) async {
                    await ref.read(groupRepositoryProvider).updateSettings(
                          widget.settings!.copyWith(autoConfirmSettlements: v),
                        );
                    ref.invalidate(groupSettingsProvider(widget.groupId));
                  },
                ),
                const Divider(),
                SwitchListTile(
                  title: const Text('Allow all members to chat'),
                  value: widget.settings!.allowAllMembersChat,
                  onChanged: (v) async {
                    await ref.read(groupRepositoryProvider).updateSettings(
                          widget.settings!.copyWith(allowAllMembersChat: v),
                        );
                    ref.invalidate(groupSettingsProvider(widget.groupId));
                  },
                ),
                const Divider(),
                SwitchListTile(
                  title: const Text('Allow all members to invite others'),
                  value: widget.settings!.whoCanInvite == 'all',
                  onChanged: (v) async {
                    await ref.read(groupRepositoryProvider).updateSettings(
                          widget.settings!.copyWith(
                            whoCanInvite: v ? 'all' : 'admins',
                          ),
                        );
                    ref.invalidate(groupSettingsProvider(widget.groupId));
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          AppButton(
            label: 'Delete Group',
            variant: AppButtonVariant.outline,
            onPressed: () async {
              final ok = await AppConfirmDialog.show(
                context,
                title: 'Delete Group',
                message:
                    'Are you sure you want to permanently delete this group?',
                confirmLabel: 'Delete',
                isDestructive: true,
              );
              if (!ok) return;
              await ref
                  .read(groupRepositoryProvider)
                  .deleteGroup(widget.groupId);
              ref.invalidate(myGroupsProvider);
              if (context.mounted) context.pop();
            },
          ),
        ],
      ],
    );
  }
}

class _ChatTab extends ConsumerStatefulWidget {
  const _ChatTab({
    required this.groupId,
    required this.members,
    required this.settings,
    required this.currentUserId,
  });

  final String groupId;
  final List<GroupMemberModel> members;
  final GroupSettingsModel? settings;
  final String currentUserId;

  @override
  ConsumerState<_ChatTab> createState() => _ChatTabState();
}

class _ChatTabState extends ConsumerState<_ChatTab> {
  final _msgCtrl = TextEditingController();
  final _inputFocusNode = FocusNode();
  bool _sending = false;
  bool _showMentionPicker = false;

  @override
  void dispose() {
    _msgCtrl.dispose();
    _inputFocusNode.dispose();
    super.dispose();
  }

  void _insertTag(String tag) {
    final text = _msgCtrl.text;
    final idx = text.lastIndexOf('@');
    final prefix = idx >= 0 ? text.substring(0, idx) : text;
    final updated = '$prefix@$tag ';
    _msgCtrl.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: updated.length),
    );
    setState(() => _showMentionPicker = false);
  }

  @override
  Widget build(BuildContext context) {
    final messagesAsync = ref.watch(groupMessagesStreamProvider(widget.groupId));
    final myMember = widget.members
        .where((m) => m.userId == widget.currentUserId)
        .firstOrNull;
    final isAdmin = myMember?.isAdmin ?? false;
    final canChat =
        isAdmin || (widget.settings?.allowAllMembersChat ?? true);

    String nameOf(String uid) =>
        widget.members.where((m) => m.userId == uid).firstOrNull?.fullName ??
        'Member';

    final mentionCandidates = widget.members
        .where((m) => m.userId != widget.currentUserId)
        .toList();

    return Column(
      children: [
        Expanded(
          child: messagesAsync.when(
            loading: () => const AppLoadingView(),
            error: (e, _) => AppErrorState(message: e.toString()),
            data: (messages) {
              if (messages.isEmpty) {
                return const AppEmptyState(
                  icon: AppIcons.mail,
                  title: 'No messages yet',
                  subtitle:
                      'Type @ in the message box to tag members or @all.',
                );
              }
              return RefreshIndicator(
                onRefresh: () async => ref.invalidate(
                  groupMessagesStreamProvider(widget.groupId),
                ),
                child: ListView.separated(
                padding: const EdgeInsets.all(AppSpacing.lg),
                itemCount: messages.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(height: AppSpacing.sm),
                itemBuilder: (_, i) {
                  final msg = messages[i];
                  final isMe = msg.senderId == widget.currentUserId;
                  return Align(
                    alignment: isMe
                        ? AlignmentDirectional.centerEnd
                        : AlignmentDirectional.centerStart,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 300),
                      child: AppCard(
                        backgroundColor:
                            isMe ? AppColors.accentGreenSoft : null,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              nameOf(msg.senderId),
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 2),
                            Text(msg.body),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
              );
            },
          ),
        ),
        if (canChat) ...[
          if (_showMentionPicker)
            Container(
              constraints: const BoxConstraints(maxHeight: 220),
              margin: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
                border: Border.all(color: AppColors.lightBorder),
              ),
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (isAdmin)
                    ListTile(
                      dense: true,
                      leading: const CircleAvatar(
                        radius: 14,
                        backgroundColor: AppColors.accentGreenSoft,
                        child: Text(
                          '@',
                          style: TextStyle(
                            color: AppColors.accentGreenDark,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      title: const Text('@all'),
                      subtitle: const Text('Notify all group members'),
                      onTap: () => _insertTag('all'),
                    ),
                  ...mentionCandidates.map(
                    (m) => ListTile(
                      dense: true,
                      leading: UserAvatar(
                        name: m.fullName,
                        imageUrl: m.avatarUrl,
                        radius: 14,
                      ),
                      title: Text(m.fullName),
                      subtitle: Text('@${m.publicId}'),
                      onTap: () => _insertTag(m.fullName),
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _msgCtrl,
                    focusNode: _inputFocusNode,
                    onTap: () {
                      if (_showMentionPicker) {
                        setState(() => _showMentionPicker = false);
                      }
                    },
                    onChanged: (value) {
                      if (value.endsWith('@')) {
                        _inputFocusNode.unfocus();
                        setState(() => _showMentionPicker = true);
                      } else if (_showMentionPicker && !value.contains('@')) {
                        setState(() => _showMentionPicker = false);
                      }
                    },
                    decoration: const InputDecoration(
                      hintText: 'Message (type @ to tag member)...',
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                FilledButton(
                  onPressed: _sending
                      ? null
                      : () async {
                          final text = _msgCtrl.text.trim();
                          if (text.isEmpty) return;
                          setState(() {
                            _sending = true;
                            _showMentionPicker = false;
                          });
                          try {
                            await ref
                                .read(groupChatRepositoryProvider)
                                .sendMessage(
                                  groupId: widget.groupId,
                                  body: text,
                                  isAnnouncement: isAdmin,
                                );
                            _msgCtrl.clear();
                          } finally {
                            if (mounted) setState(() => _sending = false);
                          }
                        },
                  child: const Text('Send'),
                ),
              ],
            ),
          ),
        ] else
          const Padding(
            padding: EdgeInsets.all(AppSpacing.md),
            child: AppCard(
              child: Text('Only admins can send messages in this group.'),
            ),
          ),
      ],
    );
  }
}

class _ActivityTab extends ConsumerWidget {
  const _ActivityTab({required this.groupId});

  final String groupId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activityAsync = ref.watch(groupActivityProvider(groupId));
    return activityAsync.when(
      loading: () => const AppLoadingView(),
      error: (e, _) => AppErrorState(message: e.toString()),
      data: (items) {
        if (items.isEmpty) {
          return const AppEmptyState(
            icon: AppIcons.info,
            title: 'No activity yet',
            subtitle: 'Group actions will appear here.',
          );
        }
        return RefreshIndicator(
          onRefresh: () async => ref.invalidate(groupActivityProvider(groupId)),
          child: ListView.separated(
          padding: const EdgeInsets.all(AppSpacing.lg),
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
          itemBuilder: (_, i) {
            final item = items[i];
            return AppCard(
              child: Row(
                children: [
                  const Icon(AppIcons.info, size: 18, color: AppColors.accentGreen),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.actionType.replaceAll('_', ' ').toUpperCase(),
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        Text(
                          item.createdAt.toLocal().toString().split('.').first,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        );
      },
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (status) {
      'approved' || 'confirmed' => (
          AppColors.accentGreenSoft,
          AppColors.accentGreenDark,
        ),
      'rejected' || 'cancelled' => (
          AppColors.negativeRedSoft,
          AppColors.negativeRed,
        ),
      _ => (AppColors.warningAmberSoft, AppColors.warningAmber),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppSpacing.pillRadius),
      ),
      child: Text(
        status.toUpperCase(),
        style: TextStyle(
          color: fg,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
