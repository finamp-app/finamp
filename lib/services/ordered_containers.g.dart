// GENERATED CODE - DO NOT MODIFY BY HAND

// ignore_for_file: deprecated_member_use_from_same_package, strict_raw_type

// dart format off


part of 'ordered_containers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

String _$isContainerOrderedHash() =>
    r'efe9479fe92e9045906c0e8c06a384247cef9f2c';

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

/// Whether the container with the given [id] is marked as ordered.
///
/// Copied from [isContainerOrdered].
@ProviderFor(isContainerOrdered)
const isContainerOrderedProvider = IsContainerOrderedFamily();

/// Whether the container with the given [id] is marked as ordered.
///
/// Copied from [isContainerOrdered].
class IsContainerOrderedFamily extends Family<bool> {
  /// Whether the container with the given [id] is marked as ordered.
  ///
  /// Copied from [isContainerOrdered].
  const IsContainerOrderedFamily();

  /// Whether the container with the given [id] is marked as ordered.
  ///
  /// Copied from [isContainerOrdered].
  IsContainerOrderedProvider call(BaseItemId id) {
    return IsContainerOrderedProvider(id);
  }

  @override
  IsContainerOrderedProvider getProviderOverride(
    covariant IsContainerOrderedProvider provider,
  ) {
    return call(provider.id);
  }

  static const Iterable<ProviderOrFamily>? _dependencies = null;

  @override
  Iterable<ProviderOrFamily>? get dependencies => _dependencies;

  static const Iterable<ProviderOrFamily>? _allTransitiveDependencies = null;

  @override
  Iterable<ProviderOrFamily>? get allTransitiveDependencies =>
      _allTransitiveDependencies;

  @override
  String? get name => r'isContainerOrderedProvider';
}

/// Whether the container with the given [id] is marked as ordered.
///
/// Copied from [isContainerOrdered].
class IsContainerOrderedProvider extends AutoDisposeProvider<bool> {
  /// Whether the container with the given [id] is marked as ordered.
  ///
  /// Copied from [isContainerOrdered].
  IsContainerOrderedProvider(BaseItemId id)
    : this._internal(
        (ref) => isContainerOrdered(ref as IsContainerOrderedRef, id),
        from: isContainerOrderedProvider,
        name: r'isContainerOrderedProvider',
        debugGetCreateSourceHash: const bool.fromEnvironment('dart.vm.product')
            ? null
            : _$isContainerOrderedHash,
        dependencies: IsContainerOrderedFamily._dependencies,
        allTransitiveDependencies:
            IsContainerOrderedFamily._allTransitiveDependencies,
        id: id,
      );

  IsContainerOrderedProvider._internal(
    super._createNotifier, {
    required super.name,
    required super.dependencies,
    required super.allTransitiveDependencies,
    required super.debugGetCreateSourceHash,
    required super.from,
    required this.id,
  }) : super.internal();

  final BaseItemId id;

  @override
  Override overrideWith(bool Function(IsContainerOrderedRef provider) create) {
    return ProviderOverride(
      origin: this,
      override: IsContainerOrderedProvider._internal(
        (ref) => create(ref as IsContainerOrderedRef),
        from: from,
        name: null,
        dependencies: null,
        allTransitiveDependencies: null,
        debugGetCreateSourceHash: null,
        id: id,
      ),
    );
  }

  @override
  AutoDisposeProviderElement<bool> createElement() {
    return _IsContainerOrderedProviderElement(this);
  }

  @override
  bool operator ==(Object other) {
    return other is IsContainerOrderedProvider && other.id == id;
  }

  @override
  int get hashCode {
    var hash = _SystemHash.combine(0, runtimeType.hashCode);
    hash = _SystemHash.combine(hash, id.hashCode);

    return _SystemHash.finish(hash);
  }
}

@Deprecated('Will be removed in 3.0. Use Ref instead')
// ignore: unused_element
mixin IsContainerOrderedRef on AutoDisposeProviderRef<bool> {
  /// The parameter `id` of this provider.
  BaseItemId get id;
}

class _IsContainerOrderedProviderElement
    extends AutoDisposeProviderElement<bool>
    with IsContainerOrderedRef {
  _IsContainerOrderedProviderElement(super.provider);

  @override
  BaseItemId get id => (origin as IsContainerOrderedProvider).id;
}

// ignore_for_file: type=lint
// ignore_for_file: subtype_of_sealed_class, invalid_use_of_internal_member, invalid_use_of_visible_for_testing_member, deprecated_member_use_from_same_package
