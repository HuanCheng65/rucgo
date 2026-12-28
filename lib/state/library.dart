import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../systems/library/library.dart';
import '../systems/library/library_repository.dart';
import 'dependencies.dart';
import 'snapshots.dart';
import 'sources.dart';

final libraryRepositoryProvider = Provider<LibraryRepository>(
  (ref) => LibraryRepository(ref.watch(sessionManagerProvider)),
  name: 'library',
);

LibraryRepository _repo(Ref ref) => ref.watch(libraryRepositoryProvider);

abstract final class LibraryKeys {
  /// 用过图书馆（打开过图书馆页）。用过的人，「今天」页与定时取数才去取在借的书。
  static const used = 'library.used';

  /// 最近搜过的，新的在前。
  static const searches = 'library.searches';

  static const all = {used, searches};
}

final libraryUsedProvider = Provider<bool>(
  (ref) => ref.watch(preferencesProvider).getBool(LibraryKeys.used) ?? false,
  name: 'libraryUsed',
);

Future<void> rememberLibraryUsed(WidgetRef ref) async {
  if (ref.read(libraryUsedProvider)) return;
  await ref.read(preferencesProvider).setBool(LibraryKeys.used, true);
  ref.invalidate(libraryUsedProvider);
}

class LibrarySearches extends Notifier<List<String>> {
  static const _keep = 8;

  @override
  List<String> build() => ref.watch(preferencesProvider).getStringList(LibraryKeys.searches) ?? const [];

  Future<void> remember(String keyword) {
    state = [keyword, for (final s in state) if (s != keyword) s].take(_keep).toList();
    return ref.read(preferencesProvider).setStringList(LibraryKeys.searches, state);
  }

  /// 撤销清除：放回原来的那些，清除之后又搜过的排在前面。
  Future<void> restore(List<String> cleared) {
    state = {...state, ...cleared}.take(_keep).toList();
    return ref.read(preferencesProvider).setStringList(LibraryKeys.searches, state);
  }

  Future<void> clear() {
    state = const [];
    return ref.read(preferencesProvider).remove(LibraryKeys.searches);
  }
}

final librarySearchesProvider =
    NotifierProvider<LibrarySearches, List<String>>(LibrarySearches.new, name: 'librarySearches');

/// 在借的书。续借之后作废重取。
final libraryLoansProvider = FutureProvider<LibraryLoans>(
  (ref) {
    ref.watch(signInEpochProvider);
    return ref.source(Sources.libraryLoans, () => _repo(ref).loans(), snapshot: loansCodec);
  },
  name: Sources.libraryLoans.name,
);

/// 借阅历史的第一页。往后翻页由界面自己接着取。
final libraryHistoryProvider = FutureProvider.autoDispose<LibraryReturned>(
  (ref) {
    ref.watch(signInEpochProvider);
    return _repo(ref).history();
  },
  name: 'libraryHistory',
);

typedef LibraryQuery = ({String keyword, LibraryCampus? campus});

/// 检索的第一页。
final librarySearchProvider = FutureProvider.autoDispose.family<LibraryFound, LibraryQuery>(
  (ref, query) => _repo(ref).search(query.keyword, campus: query.campus),
  name: 'librarySearch',
);

/// 一种书的各册，参数是书目编号。检索结果里「可借几本」与详情页共用。
final libraryCopiesProvider = FutureProvider.autoDispose.family<List<LibraryCopy>, String>(
  (ref, recordId) => _repo(ref).copies(recordId),
  name: 'libraryCopies',
);

/// 从借阅记录点进来的一本，补全书目，见 [LibraryBook.fromDetail]。
final libraryDetailProvider = FutureProvider.autoDispose.family<LibraryBook, LibraryBook>(
  (ref, known) => _repo(ref).detail(known),
  name: 'libraryDetail',
);

final libraryNotesProvider = FutureProvider.autoDispose.family<LibraryBookNotes, LibraryBook>(
  (ref, book) => _repo(ref).notes(book),
  name: 'libraryNotes',
);
