// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'subtask_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

String _$subtasksByTaskHash() => r'86435a28682ac12b9dd9c64c585bcff26d8addf8';

/// Copied from Dart SDK
class _SystemHash {
  _SystemHash._();

  static int combine(int hash, int value) {
    // ignore: parameter_assignments
    hash = 0x1fffffff & (hash + value);
    // ignore: parameter_assignments
    hash = 0x1fffffff & (hash + ((0x0007ffff & hash) << 10));
    return hash ^ (hash >> 6);
  }

  static int finish(int hash) {
    // ignore: parameter_assignments
    hash = 0x1fffffff & (hash + ((0x03ffffff & hash) << 3));
    // ignore: parameter_assignments
    hash = hash ^ (hash >> 11);
    return 0x1fffffff & (hash + ((0x00003fff & hash) << 15));
  }
}

/// Live subtasks for a given task, ordered by position. Drift's
/// `watch()` rewakes every consumer when the row changes (#80).
///
/// Copied from [subtasksByTask].
@ProviderFor(subtasksByTask)
const subtasksByTaskProvider = SubtasksByTaskFamily();

/// Live subtasks for a given task, ordered by position. Drift's
/// `watch()` rewakes every consumer when the row changes (#80).
///
/// Copied from [subtasksByTask].
class SubtasksByTaskFamily extends Family<AsyncValue<List<Subtask>>> {
  /// Live subtasks for a given task, ordered by position. Drift's
  /// `watch()` rewakes every consumer when the row changes (#80).
  ///
  /// Copied from [subtasksByTask].
  const SubtasksByTaskFamily();

  /// Live subtasks for a given task, ordered by position. Drift's
  /// `watch()` rewakes every consumer when the row changes (#80).
  ///
  /// Copied from [subtasksByTask].
  SubtasksByTaskProvider call(String taskId) {
    return SubtasksByTaskProvider(taskId);
  }

  @override
  SubtasksByTaskProvider getProviderOverride(
    covariant SubtasksByTaskProvider provider,
  ) {
    return call(provider.taskId);
  }

  static const Iterable<ProviderOrFamily>? _dependencies = null;

  @override
  Iterable<ProviderOrFamily>? get dependencies => _dependencies;

  static const Iterable<ProviderOrFamily>? _allTransitiveDependencies = null;

  @override
  Iterable<ProviderOrFamily>? get allTransitiveDependencies =>
      _allTransitiveDependencies;

  @override
  String? get name => r'subtasksByTaskProvider';
}

/// Live subtasks for a given task, ordered by position. Drift's
/// `watch()` rewakes every consumer when the row changes (#80).
///
/// Copied from [subtasksByTask].
class SubtasksByTaskProvider extends AutoDisposeStreamProvider<List<Subtask>> {
  /// Live subtasks for a given task, ordered by position. Drift's
  /// `watch()` rewakes every consumer when the row changes (#80).
  ///
  /// Copied from [subtasksByTask].
  SubtasksByTaskProvider(String taskId)
    : this._internal(
        (ref) => subtasksByTask(ref as SubtasksByTaskRef, taskId),
        from: subtasksByTaskProvider,
        name: r'subtasksByTaskProvider',
        debugGetCreateSourceHash: const bool.fromEnvironment('dart.vm.product')
            ? null
            : _$subtasksByTaskHash,
        dependencies: SubtasksByTaskFamily._dependencies,
        allTransitiveDependencies:
            SubtasksByTaskFamily._allTransitiveDependencies,
        taskId: taskId,
      );

  SubtasksByTaskProvider._internal(
    super._createNotifier, {
    required super.name,
    required super.dependencies,
    required super.allTransitiveDependencies,
    required super.debugGetCreateSourceHash,
    required super.from,
    required this.taskId,
  }) : super.internal();

  final String taskId;

  @override
  Override overrideWith(
    Stream<List<Subtask>> Function(SubtasksByTaskRef provider) create,
  ) {
    return ProviderOverride(
      origin: this,
      override: SubtasksByTaskProvider._internal(
        (ref) => create(ref as SubtasksByTaskRef),
        from: from,
        name: null,
        dependencies: null,
        allTransitiveDependencies: null,
        debugGetCreateSourceHash: null,
        taskId: taskId,
      ),
    );
  }

  @override
  AutoDisposeStreamProviderElement<List<Subtask>> createElement() {
    return _SubtasksByTaskProviderElement(this);
  }

  @override
  bool operator ==(Object other) {
    return other is SubtasksByTaskProvider && other.taskId == taskId;
  }

  @override
  int get hashCode {
    var hash = _SystemHash.combine(0, runtimeType.hashCode);
    hash = _SystemHash.combine(hash, taskId.hashCode);

    return _SystemHash.finish(hash);
  }
}

@Deprecated('Will be removed in 3.0. Use Ref instead')
// ignore: unused_element
mixin SubtasksByTaskRef on AutoDisposeStreamProviderRef<List<Subtask>> {
  /// The parameter `taskId` of this provider.
  String get taskId;
}

class _SubtasksByTaskProviderElement
    extends AutoDisposeStreamProviderElement<List<Subtask>>
    with SubtasksByTaskRef {
  _SubtasksByTaskProviderElement(super.provider);

  @override
  String get taskId => (origin as SubtasksByTaskProvider).taskId;
}

// ignore_for_file: type=lint
// ignore_for_file: subtype_of_sealed_class, invalid_use_of_internal_member, invalid_use_of_visible_for_testing_member, deprecated_member_use_from_same_package
