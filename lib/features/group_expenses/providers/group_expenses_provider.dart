import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/services/finance/group_balance_service.dart';
import '../../../core/services/finance/settlement_optimizer_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../groups/providers/groups_provider.dart';
import '../../settlements/providers/settlements_provider.dart';
import '../data/group_expense_models.dart';
import '../data/group_expense_repository.dart';

final groupExpensesProvider =
    FutureProvider.family<List<GroupExpenseModel>, String>((ref, groupId) async {
  return ref.read(groupExpenseRepositoryProvider).fetchExpenses(groupId);
});

/// Computes netted member balances from approved expenses & confirmed settlements.
final groupBalancesProvider =
    Provider.family<AsyncValue<Map<String, MemberBalanceSummary>>, String>(
        (ref, groupId) {
  final membersAsync = ref.watch(groupMembersProvider(groupId));
  final expensesAsync = ref.watch(groupExpensesProvider(groupId));
  final settlementsAsync = ref.watch(groupSettlementsProvider(groupId));

  if (membersAsync.isLoading ||
      expensesAsync.isLoading ||
      settlementsAsync.isLoading) {
    return const AsyncLoading();
  }
  if (membersAsync.hasError) {
    return AsyncError(membersAsync.error!, membersAsync.stackTrace!);
  }
  if (expensesAsync.hasError) {
    return AsyncError(expensesAsync.error!, expensesAsync.stackTrace!);
  }
  if (settlementsAsync.hasError) {
    return AsyncError(settlementsAsync.error!, settlementsAsync.stackTrace!);
  }

  final members = membersAsync.valueOrNull ?? const [];
  final expenses = expensesAsync.valueOrNull ?? const [];
  final settlements = settlementsAsync.valueOrNull ?? const [];

  final approvedEntries = expenses
      .where((e) => e.isApproved)
      .map(
        (e) => GroupExpenseLedgerEntry(
          payersMinor: {
            for (final p in e.payers) p.userId: p.paidAmountMinor,
          },
          sharesMinor: {
            for (final s in e.participants) s.userId: s.shareAmountMinor,
          },
        ),
      )
      .toList();

  final confirmedEntries = settlements
      .where((s) => s.isConfirmed)
      .map(
        (s) => ConfirmedSettlementEntry(
          senderId: s.senderId,
          receiverId: s.receiverId,
          amountMinor: s.amountMinor,
        ),
      )
      .toList();

  final balances = GroupBalanceService.calculateBalances(
    memberIds: members.map((m) => m.userId),
    approvedExpenses: approvedEntries,
    confirmedSettlements: confirmedEntries,
  );

  return AsyncData(balances);
});

/// Computes minimal settlement transactions for a group.
final groupSuggestedSettlementsProvider =
    Provider.family<List<SuggestedSettlement>, String>((ref, groupId) {
  final balances = ref.watch(groupBalancesProvider(groupId)).valueOrNull;
  if (balances == null) return const [];

  final netMap = {
    for (final entry in balances.entries) entry.key: entry.value.netBalanceMinor,
  };
  return SettlementOptimizerService.optimize(netMap);
});

final myGroupExpenseSharesProvider =
    FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return const [];
  return ref.read(groupExpenseRepositoryProvider).fetchMyGroupExpenseShares();
});

class PaginatedGroupExpensesState {
  const PaginatedGroupExpensesState({
    this.items = const [],
    this.hasMore = false,
    this.isLoading = true,
    this.isLoadingMore = false,
    this.error,
  });

  final List<GroupExpenseModel> items;
  final bool hasMore;
  final bool isLoading;
  final bool isLoadingMore;
  final Object? error;

  PaginatedGroupExpensesState copyWith({
    List<GroupExpenseModel>? items,
    bool? hasMore,
    bool? isLoading,
    bool? isLoadingMore,
    Object? error,
    bool clearError = false,
  }) {
    return PaginatedGroupExpensesState(
      items: items ?? this.items,
      hasMore: hasMore ?? this.hasMore,
      isLoading: isLoading ?? this.isLoading,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class PaginatedGroupExpensesNotifier
    extends StateNotifier<PaginatedGroupExpensesState> {
  PaginatedGroupExpensesNotifier(this._repo, this.groupId)
      : super(const PaginatedGroupExpensesState()) {
    loadInitial();
  }

  final GroupExpenseRepository _repo;
  final String groupId;

  static const int _pageSize = 15;
  static const int _minScreenItems = 8;

  late DateTime _currentMonthStart;
  int _olderOffset = 0;

  Future<void> loadInitial() async {
    state = state.copyWith(isLoading: true, clearError: true);
    _olderOffset = 0;
    final now = DateTime.now();
    _currentMonthStart = DateTime(now.year, now.month, 1);
    final currentMonthEnd = DateTime(now.year, now.month + 1, 0);

    try {
      final currentItems = await _repo.fetchExpensesInDateRange(
        groupId,
        fromDate: _currentMonthStart,
        toDate: currentMonthEnd,
      );
      var hasMore = await _repo.hasExpensesBefore(groupId, _currentMonthStart);
      final combined = <GroupExpenseModel>[...currentItems];

      // If current month doesn't fill a screen and older data exists, auto-load first older batch.
      if (combined.length < _minScreenItems && hasMore) {
        final olderBatch = await _repo.fetchOlderExpensesPage(
          groupId,
          beforeDate: _currentMonthStart,
          limit: _pageSize,
          offset: _olderOffset,
        );
        combined.addAll(olderBatch);
        _olderOffset += olderBatch.length;
        hasMore = olderBatch.length == _pageSize;
      }

      state = PaginatedGroupExpensesState(
        items: combined,
        hasMore: hasMore,
        isLoading: false,
      );
    } catch (e) {
      state = state.copyWith(isLoading: false, error: e);
    }
  }

  Future<void> loadMore() async {
    if (!state.hasMore || state.isLoadingMore || state.isLoading) return;
    state = state.copyWith(isLoadingMore: true);

    try {
      final batch = await _repo.fetchOlderExpensesPage(
        groupId,
        beforeDate: _currentMonthStart,
        limit: _pageSize,
        offset: _olderOffset,
      );
      _olderOffset += batch.length;
      state = state.copyWith(
        items: [...state.items, ...batch],
        hasMore: batch.length == _pageSize,
        isLoadingMore: false,
      );
    } catch (e) {
      state = state.copyWith(isLoadingMore: false, error: e);
    }
  }
}

final paginatedGroupExpensesProvider = StateNotifierProvider.family<
    PaginatedGroupExpensesNotifier,
    PaginatedGroupExpensesState,
    String>((ref, groupId) {
  return PaginatedGroupExpensesNotifier(
    ref.read(groupExpenseRepositoryProvider),
    groupId,
  );
});
