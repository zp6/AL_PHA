// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'sync_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

String _$syncApiClientHash() => r'b52c1537e9a470f62d2d2c97add93540a4328422';

/// SyncApiClient as a Riverpod provider so tests can substitute a
/// fake — needed for testing concurrency / race / retry behavior
/// without hitting the real Lambda endpoints.
///
/// Copied from [syncApiClient].
@ProviderFor(syncApiClient)
final syncApiClientProvider = Provider<SyncApiClient>.internal(
  syncApiClient,
  name: r'syncApiClientProvider',
  debugGetCreateSourceHash: const bool.fromEnvironment('dart.vm.product')
      ? null
      : _$syncApiClientHash,
  dependencies: null,
  allTransitiveDependencies: null,
);

@Deprecated('Will be removed in 3.0. Use Ref instead')
// ignore: unused_element
typedef SyncApiClientRef = ProviderRef<SyncApiClient>;
String _$syncHash() => r'fab4b83d37514eb44c386f48b68b366f18c87cf8';

/// See also [Sync].
@ProviderFor(Sync)
final syncProvider =
    NotifierProvider<
      Sync,
      ({SyncState status, String? lastError, DateTime? lastSyncTime})
    >.internal(
      Sync.new,
      name: r'syncProvider',
      debugGetCreateSourceHash: const bool.fromEnvironment('dart.vm.product')
          ? null
          : _$syncHash,
      dependencies: null,
      allTransitiveDependencies: null,
    );

typedef _$Sync =
    Notifier<({SyncState status, String? lastError, DateTime? lastSyncTime})>;
// ignore_for_file: type=lint
// ignore_for_file: subtype_of_sealed_class, invalid_use_of_internal_member, invalid_use_of_visible_for_testing_member, deprecated_member_use_from_same_package
