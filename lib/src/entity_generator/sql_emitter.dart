import 'dart:convert';

import 'package:nodus/nodus.dart';

import 'member_operations.dart' show ResolvedIdentity;
import 'model.dart';

const supabaseApiRoles = 'public, anon, authenticated, service_role';

/// Change-log rows below this sequence are committed. A row is written with a
/// staged sequence at or above it and receives its committed sequence when
/// its transaction commits, so only the writing transaction ever sees one.
const stagedChangeSequenceFloor = 4611686018427387904;

/// Precedes a push a function makes on its caller's behalf: the pushes it
/// nests then commit their sequences with the transaction instead of taking
/// the change-log lock as each one answers.
const deferChangeSequencesSql =
    "perform pg_catalog.set_config('nodus.change_sequences', 'at_commit', true);";

String emitSupabaseSql(
  EntitySpec spec, {
  EntitySpec? activitySource,
  ActiveRelationshipCollectionSpec? activeRelationship,
  bool includeSharedTables = true,
  bool? includeOrderScopeTable,
  bool includeEntityPull = true,
  String? pushGuard,
}) {
  final buffer = StringBuffer()
    ..writeln('-- GENERATED FILE. DO NOT EDIT.')
    ..writeln('-- Source: ${spec.inputImport}')
    ..writeln('-- Entity declarations are the schema source of truth.')
    ..writeln();
  // A reference declaring `matching` agrees with its target on those
  // columns: the target keys them with its id, and this row's foreign key
  // names them together.
  final matchingReferences = [
    for (final field in spec.fields)
      if (field.reference case final reference?
          when reference.matchingColumns.isNotEmpty)
        (field, reference),
  ];
  for (final (_, reference) in matchingReferences) {
    final columns = [
      EntityConventions.idColumnName,
      ...reference.matchingColumns.values,
    ];
    buffer
      ..writeln(
        'create unique index if not exists '
        '${generatedIndexName(tableName: reference.targetTableName, columns: columns)} '
        'on public.${reference.targetTableName} (${columns.join(', ')});',
      )
      ..writeln();
  }
  buffer.writeln('create table if not exists public.${spec.tableName} (');

  final columns = spec.fields.map((field) {
    final clauses = <String>[
      '  ${field.columnName} ${postgresType(field)}',
      if (!field.nullable) 'not null',
      if (field.isId) 'primary key',
      if (field.name == spec.ownerField.name)
        'references auth.users (id) on delete cascade',
      if (field.isParticipant && field.reference == null)
        'references auth.users (id) on delete cascade',
      if (field.reference case final reference?)
        'references public.${reference.targetTableName} '
            '(${EntityConventions.idColumnName}) on delete '
            '${_postgresDeleteAction(reference.onDelete)} '
            'deferrable initially deferred',
      if (field.name == spec.serverVersionField.name)
        'default 1'
      else if (field.name == EntityConventions.createdAtFieldName &&
          field.serverGenerated)
        'default now()'
      else if (field.autoUpdated)
        'default now()'
      else if (field.defaultValue != null)
        'default ${_sqlDefaultLiteral(field)}',
      if (field.normalization == FieldNormalization.trim)
        field.nullable
            ? 'check (${field.columnName} is null or ${field.columnName} = btrim(${field.columnName}))'
            : 'check (${field.columnName} = btrim(${field.columnName}))',
      if (field.normalization == FieldNormalization.trimToNull)
        'check (${field.columnName} is null or (${field.columnName} = btrim(${field.columnName}) and char_length(${field.columnName}) > 0))',
      if (field.minLength != null)
        "check (char_length(${field.allowWhitespace ? field.columnName : 'btrim(${field.columnName})'}) >= ${field.minLength})",
      if (field.maxLength != null)
        "check (char_length(${field.columnName}) <= ${field.maxLength})",
      if (field.minValue != null)
        'check (${field.columnName} >= ${field.minValue})',
      if (field.maxValue != null)
        'check (${field.columnName} <= ${field.maxValue})',
      if (field.allowedValues.isNotEmpty)
        'check (${field.columnName} in '
            '(${field.allowedValues.map(_sqlLiteral).join(', ')}))',
      if (field.reserved.isNotEmpty)
        'check (${switch (field.reservedUnless) {
              final other? => '${spec.fields.singleWhere((candidate) => candidate.name == other).columnName} is not null or ',
              null => '',
            }}lower(btrim(${field.columnName})) not in '
            '(${field.reserved.map((value) => _sqlLiteral(value.trim().toLowerCase())).join(', ')}))',
      if (field.greaterThan case final otherName?)
        'check (${field.columnName} > '
            '${spec.fields.singleWhere((candidate) => candidate.name == otherName).columnName})',
      if (field.greaterThanOrEqual case final otherName?)
        'check (${field.columnName} >= '
            '${spec.fields.singleWhere((candidate) => candidate.name == otherName).columnName})',
      if (field.requires case final otherName?)
        'check (${field.columnName} is null or '
            '${spec.fields.singleWhere((candidate) => candidate.name == otherName).columnName} is not null)',
      if (field.notEqualTo case final otherName?)
        'check (${field.columnName} is null or '
            '${spec.fields.singleWhere((candidate) => candidate.name == otherName).columnName} is null or '
            '${field.columnName} <> '
            '${spec.fields.singleWhere((candidate) => candidate.name == otherName).columnName})',
      if (field.isEnum)
        "check (${field.columnName} in (${field.enumWireValues.map(_sqlLiteral).join(', ')}))",
      if (field.name == EntityConventions.orderRankFieldName)
        "check (${field.columnName} ~ '^[0-9]{78}\$' and "
            "${field.columnName}::numeric > 0 and "
            "${field.columnName}::numeric < "
            "${GeneratedOrderRanks.upperBoundaryValue}::numeric)",
    ];
    return clauses.join(' ');
  }).toList();
  for (final group in spec.exclusiveFieldGroups) {
    final terms = group.fields
        .map((name) {
          final column = spec.fields
              .singleWhere((field) => field.name == name)
              .columnName;
          return '(($column is not null)::integer)';
        })
        .join(' + ');
    columns.add('  check (($terms) ${group.allowNone ? '<=' : '='} 1)');
  }
  for (final variant in spec.persistedVariants) {
    for (final variantCase in variant.cases) {
      final presence = variantCase.presenceField;
      if (presence == null) continue;
      for (final parameter in variantCase.constructorParameters) {
        if (parameter.fieldName == presence.name) continue;
        final component = variantCase.fields.singleWhere(
          (field) => field.name == parameter.fieldName,
        );
        columns.add(
          component.persistedVariantComponentNullable == false
              ? '  check (${presence.columnName} is null or '
                    '${component.columnName} is not null)'
              : '  check (${component.columnName} is null or '
                    '${presence.columnName} is not null)',
        );
      }
    }
  }
  for (final (field, reference) in matchingReferences) {
    columns.add(
      '  foreign key (${[field.columnName, ...reference.matchingColumns.keys].join(', ')}) '
      'references public.${reference.targetTableName} '
      '(${[EntityConventions.idColumnName, ...reference.matchingColumns.values].join(', ')}) '
      'on delete ${_postgresDeleteAction(reference.onDelete)} '
      'deferrable initially deferred',
    );
  }
  for (final index in spec.compoundIndexes.where(
    (candidate) => candidate.unordered,
  )) {
    final other = spec.fields.singleWhere(
      (field) => field.name == index.fields.single,
    );
    columns.add(
      '  check (${spec.ownerField.columnName} <> ${other.columnName})',
    );
  }
  buffer
    ..writeln(columns.join(',\n'))
    ..writeln(');')
    ..writeln();

  final autoUpdated = spec.fields
      .where((field) => field.autoUpdated)
      .firstOrNull;
  if (autoUpdated != null) {
    buffer
      ..writeln(
        'create or replace function public.touch_${spec.tableName}_${autoUpdated.columnName}()',
      )
      ..writeln(
        'returns trigger language plpgsql set search_path = \'\' as \$\$',
      )
      ..writeln('begin')
      ..writeln('  new.${autoUpdated.columnName} := now();')
      ..writeln('  return new;')
      ..writeln('end;')
      ..writeln('\$\$;')
      ..writeln(
        'revoke all on function public.touch_${spec.tableName}_${autoUpdated.columnName}() '
        'from public, anon, authenticated, service_role;',
      )
      ..writeln(
        'drop trigger if exists ${spec.tableName}_touch_${autoUpdated.columnName} '
        'on public.${spec.tableName};',
      )
      ..writeln(
        'create trigger ${spec.tableName}_touch_${autoUpdated.columnName} '
        'before update on public.${spec.tableName} for each row execute '
        'function public.touch_${spec.tableName}_${autoUpdated.columnName}();',
      )
      ..writeln();
  }

  final serverManaged = spec.fields
      .where((field) => field.isServerManaged)
      .toList(growable: false);
  if (serverManaged.isNotEmpty) {
    final changedPredicate = serverManaged
        .map(
          (field) =>
              'new.${field.columnName} is distinct from old.${field.columnName}',
        )
        .join(' or ');
    buffer
      ..writeln(
        'create or replace function public.version_${spec.tableName}_server_changes()',
      )
      ..writeln(
        'returns trigger language plpgsql set search_path = \'\' as \$\$',
      )
      ..writeln('begin')
      ..writeln(
        '  if new.${spec.serverVersionField.columnName} = '
        'old.${spec.serverVersionField.columnName}',
      )
      ..writeln('      and ($changedPredicate) then')
      ..writeln(
        '    new.${spec.serverVersionField.columnName} := '
        'old.${spec.serverVersionField.columnName} + 1;',
      )
      ..writeln('  end if;')
      ..writeln('  return new;')
      ..writeln('end;')
      ..writeln('\$\$;')
      ..writeln(
        'revoke all on function public.version_${spec.tableName}_server_changes() '
        'from $supabaseApiRoles;',
      )
      ..writeln(
        'drop trigger if exists ${spec.tableName}_version_server_changes '
        'on public.${spec.tableName};',
      )
      ..writeln(
        'create trigger ${spec.tableName}_version_server_changes '
        'before update on public.${spec.tableName} for each row execute '
        'function public.version_${spec.tableName}_server_changes();',
      )
      ..writeln();
  }

  for (final index in spec.postgresIndexes) {
    final unique = index.unique ? 'unique ' : '';
    final columns = spec.indexColumns(index);
    final terms = index.unordered
        ? ['least(${columns.join(', ')})', 'greatest(${columns.join(', ')})']
        : columns;
    final name = spec.indexName(index);
    final condition = index.condition;
    final where = index.activeOnly
        ? ' where ${EntityConventions.deletedAtColumnName} is null'
        : condition == null
        ? ''
        : ' where ${spec.fields.singleWhere((field) => field.name == condition.field).columnName} '
              'in (${condition.values.map(_sqlLiteral).join(', ')})'
              '${condition.absentFields.map((name) => ' and ${spec.fields.singleWhere((field) => field.name == name).columnName} is null').join()}';
    buffer.writeln(
      'create ${unique}index if not exists '
      '$name '
      'on public.${spec.tableName} (${terms.join(', ')})$where;',
    );
  }

  _emitCollaborationTable(buffer, spec);
  _emitAccessReferenceFunction(buffer, spec);
  _emitTargetEditorFunction(buffer, spec);
  _emitRelationshipAccessPlaceholders(buffer, spec);
  _emitRls(buffer, spec, activitySource: activitySource);
  _emitSyncInfrastructure(
    buffer,
    spec,
    includeSharedTables: includeSharedTables,
    includeOrderScopeTable: includeOrderScopeTable ?? spec.hasOrderedCapability,
  );
  _emitEntityFunctions(
    buffer,
    spec,
    activitySource: activitySource,
    activeRelationship: activeRelationship,
    includePull: includeEntityPull,
    pushGuard: pushGuard,
  );
  return buffer.toString();
}

void _emitRelationshipAccessPlaceholders(StringBuffer buffer, EntitySpec spec) {
  for (final operation in spec.relationshipAccessOperations) {
    buffer
      ..writeln()
      ..writeln(
        'create or replace function public.is_${spec.tableName}_relationship_${operation.name}('
        'p_id uuid)',
      )
      ..writeln('returns boolean language sql immutable security definer')
      ..writeln("set search_path = '' as \$\$ select false; \$\$;")
      ..writeln(
        'revoke all on function public.is_${spec.tableName}_relationship_${operation.name}(uuid) '
        'from $supabaseApiRoles;',
      );
  }
  if (spec.relationshipAccessOperations.contains(RlsOperation.select)) {
    _emitIdSetPlaceholder(
      buffer,
      relationshipSelectIdsFunction(spec.tableName),
    );
  }
}

/// Declares the set-returning [function] empty until the graph defines it,
/// so the policies of earlier entities can already probe it.
void _emitIdSetPlaceholder(StringBuffer buffer, String function) {
  buffer
    ..writeln()
    ..writeln('create or replace function public.$function()')
    ..writeln('returns setof uuid language sql immutable security definer')
    ..writeln(
      "set search_path = '' as \$\$ select null::uuid where false; \$\$;",
    )
    ..writeln(
      'revoke all on function public.$function() from $supabaseApiRoles;',
    );
}

/// The set-returning function holding the ids of [tableName] rows the caller
/// reads through relationships.
String relationshipSelectIdsFunction(String tableName) =>
    '${tableName}_relationship_select_ids';

/// The set-returning function holding the ids of [tableName] rows the caller
/// collaborates on as an accepted member or, where collaboration is
/// inherited, as the owner of a row above them.
String collaboratorIdsFunction(String tableName) =>
    '${tableName}_collaborator_ids';

/// The set-returning function holding the ids of [tableName] rows the caller
/// reads as a member in any readable state.
String viewerIdsFunction(String tableName) => '${tableName}_viewer_ids';

/// The function giving a [tableName] row and the rows above it.
String lineageFunction(String tableName) => '${tableName}_lineage';

/// The function giving the owners of the rows above a [tableName] row, other
/// than its own owner, who collaborate on it.
String ancestorOwnersFunction(String tableName) =>
    '${tableName}_ancestor_owners';

/// Row [idExpression] is in the set [function] returns. A row policy
/// evaluates the set once per statement, instead of walking memberships,
/// lineages or relationships for every row it filters.
String _idSetProbe(String idExpression, String function) =>
    '$idExpression in (select public.$function())';

/// Relationship access to row [idExpression] of [tableName] for [operation]
/// in a row policy. A select scans many rows, so it probes the set of rows
/// the caller reaches; writes name single rows, which the per-row predicate
/// checks more cheaply.
String _relationshipPolicyExpression(
  String tableName,
  RlsOperation operation,
  String idExpression,
) => operation == RlsOperation.select
    ? _idSetProbe(idExpression, relationshipSelectIdsFunction(tableName))
    : 'public.is_${tableName}_relationship_${operation.name}($idExpression)';

void _emitCollaborationTable(StringBuffer buffer, EntitySpec spec) {
  final collaboration = spec.security.collaboration;
  if (collaboration == null || collaboration.isWorkflow) {
    final ownerColumn = spec.ownerField.columnName;
    buffer
      ..writeln()
      ..writeln(
        'create or replace function public.is_${spec.tableName}_owner('
        'p_id uuid)',
      )
      ..writeln('returns boolean language sql stable security definer')
      ..writeln("set search_path = '' as \$\$")
      ..writeln(
        '  select exists (select 1 from public.${spec.tableName} entity '
        'where entity.${spec.idField.columnName} = p_id and '
        'entity.$ownerColumn = auth.uid());',
      )
      ..writeln('\$\$;')
      ..writeln(
        'create or replace function public.is_${spec.tableName}_collaborator('
        'p_id uuid)',
      )
      ..writeln('returns boolean language sql immutable security definer')
      ..writeln("set search_path = '' as \$\$ select false; \$\$;")
      ..writeln(
        'revoke all on function public.is_${spec.tableName}_owner(uuid) '
        'from $supabaseApiRoles;',
      )
      ..writeln(
        'revoke all on function public.is_${spec.tableName}_collaborator(uuid) '
        'from $supabaseApiRoles;',
      )
      ..writeln(
        'grant execute on function public.is_${spec.tableName}_owner(uuid) '
        'to authenticated;',
      )
      ..writeln(
        'grant execute on function public.is_${spec.tableName}_collaborator(uuid) '
        'to authenticated;',
      );
    if (collaboration?.hasAdditionalReadableStates ?? false) {
      buffer
        ..writeln(
          'create or replace function public.is_${spec.tableName}_viewer('
          'p_id uuid)',
        )
        ..writeln('returns boolean language sql immutable security definer')
        ..writeln("set search_path = '' as \$\$ select false; \$\$;")
        ..writeln(
          'revoke all on function public.is_${spec.tableName}_viewer(uuid) '
          'from $supabaseApiRoles;',
        );
      _emitIdSetPlaceholder(buffer, viewerIdsFunction(spec.tableName));
    }
    if (collaboration != null) {
      _emitIdSetPlaceholder(buffer, collaboratorIdsFunction(spec.tableName));
    }
    if (collaboration?.separatesEditors ?? false) {
      buffer
        ..writeln(
          'create or replace function public.is_${spec.tableName}_editor('
          'p_id uuid)',
        )
        ..writeln('returns boolean language sql immutable security definer')
        ..writeln("set search_path = '' as \$\$ select false; \$\$;")
        ..writeln(
          'revoke all on function public.is_${spec.tableName}_editor(uuid) '
          'from $supabaseApiRoles;',
        );
    }
    _emitParticipantFunction(buffer, spec);
    return;
  }
  final activeField = collaboration.activeField!;
  buffer
    ..writeln()
    ..writeln(
      'create table if not exists public.${collaboration.membershipTable} (',
    )
    ..writeln(
      '  ${collaboration.entityForeignKey} uuid not null references '
      'public.${spec.tableName} (${spec.idField.columnName}) on delete cascade,',
    )
    ..writeln(
      '  ${collaboration.userForeignKey} uuid not null references '
      'auth.users (id) on delete cascade,',
    )
    ..writeln('  $activeField boolean not null default true,')
    ..writeln(
      '  primary key (${collaboration.entityForeignKey}, '
      '${collaboration.userForeignKey})',
    )
    ..writeln(');')
    ..writeln(
      'alter table public.${collaboration.membershipTable} '
      'enable row level security;',
    )
    ..writeln()
    ..writeln(
      'create or replace function public.is_${spec.tableName}_owner(p_id uuid)',
    )
    ..writeln('returns boolean language sql stable security definer')
    ..writeln("set search_path = '' as \$\$")
    ..writeln(
      '  select exists (select 1 from public.${spec.tableName} entity '
      'where entity.${spec.idField.columnName} = p_id and '
      'entity.${spec.ownerField.columnName} = auth.uid());',
    )
    ..writeln('\$\$;')
    ..writeln(
      'drop policy if exists ${collaboration.membershipTable}_select on '
      'public.${collaboration.membershipTable};',
    )
    ..writeln(
      'drop policy if exists ${collaboration.membershipTable}_owner_insert on '
      'public.${collaboration.membershipTable};',
    )
    ..writeln(
      'drop policy if exists ${collaboration.membershipTable}_owner_update on '
      'public.${collaboration.membershipTable};',
    )
    ..writeln(
      'drop policy if exists ${collaboration.membershipTable}_owner_delete on '
      'public.${collaboration.membershipTable};',
    )
    ..writeln(
      'create or replace function public.is_${spec.tableName}_collaborator('
      'p_id uuid)',
    )
    ..writeln('returns boolean language sql stable security definer')
    ..writeln("set search_path = '' as \$\$")
    ..writeln(
      '  select exists (select 1 from public.${collaboration.membershipTable} '
      'member where member.${collaboration.entityForeignKey} = p_id and '
      'member.${collaboration.userForeignKey} = auth.uid() and '
      'member.$activeField);',
    )
    ..writeln('\$\$;')
    ..writeln(
      'revoke all on function public.is_${spec.tableName}_owner(uuid) '
      'from $supabaseApiRoles;',
    )
    ..writeln(
      'revoke all on function public.is_${spec.tableName}_collaborator(uuid) '
      'from $supabaseApiRoles;',
    )
    ..writeln(
      'grant execute on function public.is_${spec.tableName}_owner(uuid) '
      'to authenticated;',
    )
    ..writeln(
      'grant execute on function public.is_${spec.tableName}_collaborator(uuid) '
      'to authenticated;',
    )
    ..writeln(
      'create or replace function public.'
      '${collaboratorIdsFunction(spec.tableName)}()',
    )
    ..writeln('returns setof uuid language sql stable security definer')
    ..writeln("set search_path = '' as \$\$")
    ..writeln(
      '  select member.${collaboration.entityForeignKey} from '
      'public.${collaboration.membershipTable} member where '
      'member.${collaboration.userForeignKey} = (select auth.uid()) and '
      'member.$activeField;',
    )
    ..writeln('\$\$;')
    ..writeln(
      'revoke all on function public.'
      '${collaboratorIdsFunction(spec.tableName)}() from $supabaseApiRoles;',
    )
    ..writeln(
      'grant execute on function public.'
      '${collaboratorIdsFunction(spec.tableName)}() to authenticated;',
    )
    ..writeln(
      'create policy ${collaboration.membershipTable}_select on '
      'public.${collaboration.membershipTable} for select to authenticated '
      'using (${collaboration.userForeignKey} = (select auth.uid()) or '
      'public.is_${spec.tableName}_owner(${collaboration.entityForeignKey}));',
    )
    ..writeln(
      'create policy ${collaboration.membershipTable}_owner_insert on '
      'public.${collaboration.membershipTable} for insert to authenticated '
      'with check (public.is_${spec.tableName}_owner('
      '${collaboration.entityForeignKey}));',
    )
    ..writeln(
      'create policy ${collaboration.membershipTable}_owner_update on '
      'public.${collaboration.membershipTable} for update to authenticated '
      'using (public.is_${spec.tableName}_owner('
      '${collaboration.entityForeignKey})) with check '
      '(public.is_${spec.tableName}_owner('
      '${collaboration.entityForeignKey}));',
    )
    ..writeln(
      'create policy ${collaboration.membershipTable}_owner_delete on '
      'public.${collaboration.membershipTable} for delete to authenticated '
      'using (public.is_${spec.tableName}_owner('
      '${collaboration.entityForeignKey}));',
    )
    ..writeln(
      'revoke all on public.${collaboration.membershipTable} from anon;',
    );
  buffer
    ..writeln(
      'revoke all on public.${collaboration.membershipTable} '
      'from authenticated;',
    )
    ..writeln(
      'grant select on public.${collaboration.membershipTable} to authenticated;',
    );
  _emitParticipantFunction(buffer, spec);
}

void _emitParticipantFunction(StringBuffer buffer, EntitySpec spec) {
  final participantFields = spec.participantFields;
  if (participantFields.isEmpty) return;
  final predicate = participantFields
      .map((field) => 'entity.${field.columnName} = auth.uid()')
      .join(' or ');
  buffer
    ..writeln()
    ..writeln(
      'create or replace function public.is_${spec.tableName}_participant('
      'p_id uuid)',
    )
    ..writeln('returns boolean language sql stable security definer')
    ..writeln("set search_path = '' as \$\$")
    ..writeln(
      '  select exists (select 1 from public.${spec.tableName} entity '
      'where entity.${spec.idField.columnName} = p_id and '
      '($predicate));',
    )
    ..writeln('\$\$;')
    ..writeln(
      'revoke all on function public.is_${spec.tableName}_participant(uuid) '
      'from $supabaseApiRoles;',
    )
    ..writeln(
      'grant execute on function public.is_${spec.tableName}_participant(uuid) '
      'to authenticated;',
    );
}

/// `is_<table>_target_editor`: whether the caller edits, without owning, the
/// target of the membership row named by its id.
void _emitTargetEditorFunction(StringBuffer buffer, EntitySpec spec) {
  final target = spec.editorTargetField;
  if (target == null) return;
  final name = targetEditorFunction(spec.tableName);
  final editor = targetEditorByIdExpression(
    target.reference!,
    'entity.${target.columnName}',
  );
  buffer
    ..writeln()
    ..writeln('create or replace function public.$name(p_id uuid)')
    ..writeln('returns boolean language sql stable security definer')
    ..writeln("set search_path = '' as \$\$")
    ..writeln(
      '  select exists (select 1 from public.${spec.tableName} entity '
      'where entity.${spec.idField.columnName} = p_id and ($editor));',
    )
    ..writeln('\$\$;')
    ..writeln(
      'revoke all on function public.$name(uuid) from $supabaseApiRoles;',
    )
    ..writeln('grant execute on function public.$name(uuid) to authenticated;');
}

String targetEditorFunction(String tableName) =>
    'is_${tableName}_target_editor';

void _emitAccessReferenceFunction(StringBuffer buffer, EntitySpec spec) {
  if (spec.accessReferenceFields.isEmpty) return;
  _emitAccessReferenceFunctionNamed(
    buffer,
    spec,
    name: 'is_${spec.tableName}_reference',
    write: false,
  );
  if (_separatesReferenceWrites(spec)) {
    _emitAccessReferenceFunctionNamed(
      buffer,
      spec,
      name: 'is_${spec.tableName}_reference_write',
      write: true,
    );
  }
}

/// Whether a referenced target grants writes to fewer users than it grants
/// reads, so reference-derived writes need their own predicate: it separates
/// editors from read-only collaborators, or is readable through a
/// relationship.
bool _separatesReferenceWrites(EntitySpec spec) =>
    spec.accessReferenceFields.any((field) {
      final reference = field.reference!;
      return (reference.targetCollaboration?.separatesEditors ?? false) ||
          reference.targetReadableByRelationship;
    });

void _emitAccessReferenceFunctionNamed(
  StringBuffer buffer,
  EntitySpec spec, {
  required String name,
  required bool write,
}) {
  final access = _accessReferenceExpression(
    spec,
    idFor: (field) => 'entity.${field.columnName}',
    write: write,
  );
  final ownership = _ownershipReferenceExpression(
    spec,
    idFor: (field) => 'entity.${field.columnName}',
    rowOwner: 'entity.${spec.ownerField.columnName}',
  );
  final predicate = ownership == null ? access : '($access) and ($ownership)';
  buffer
    ..writeln()
    ..writeln('create or replace function public.$name(p_id uuid)')
    ..writeln('returns boolean language sql stable security definer')
    ..writeln("set search_path = '' as \$\$")
    ..writeln(
      '  select exists (select 1 from public.${spec.tableName} entity '
      'where entity.${spec.idField.columnName} = p_id and ($predicate));',
    )
    ..writeln('\$\$;')
    ..writeln(
      'revoke all on function public.$name(uuid) from $supabaseApiRoles;',
    )
    ..writeln('grant execute on function public.$name(uuid) to authenticated;');
}

void _emitRls(
  StringBuffer buffer,
  EntitySpec spec, {
  EntitySpec? activitySource,
}) {
  buffer
    ..writeln()
    ..writeln(
      'alter table public.${spec.tableName} enable row level security;',
    );

  if (activitySource != null) {
    final subject = '${spec.tableName}.subject_id';
    final owner = '${spec.tableName}.${spec.ownerField.columnName}';
    final actor = '${spec.tableName}.actor_id';
    final sourceReadAccess = _activitySourceAccessExpression(
      activitySource,
      subject,
      operations: const {RlsOperation.select},
      policy: true,
    );
    final sourceWriteAccess = _activitySourceAccessExpression(
      activitySource,
      subject,
    );
    final sourceOwner =
        '(select source.${activitySource.ownerField.columnName} from '
        'public.${activitySource.tableName} source where '
        'source.${activitySource.idField.columnName} = $subject)';
    final selectPolicy = '${spec.tableName}_select_source';
    final insertPolicy = '${spec.tableName}_insert_source_operation';
    buffer
      ..writeln(
        'drop policy if exists $selectPolicy on public.${spec.tableName};',
      )
      ..writeln(
        'create policy $selectPolicy on public.${spec.tableName} for select '
        'to authenticated using (($owner = $sourceOwner) and '
        '($sourceReadAccess));',
      )
      ..writeln(
        'drop policy if exists $insertPolicy on public.${spec.tableName};',
      )
      ..writeln(
        'create policy $insertPolicy on public.${spec.tableName} for insert '
        'to authenticated with check (($actor = auth.uid()) and '
        '($owner = $sourceOwner) and ($sourceWriteAccess));',
      );
  } else {
    // One permissive policy per command, its grants in ascending cost.
    // Postgres evaluates the arms of an OR in order and stops at the first
    // true one, but combines separate permissive policies in an order of its
    // own, which ran relationship lookups before the owner comparison on
    // every row.
    final grantsByOperation = <RlsOperation, List<RlsPrincipal>>{};
    for (final grant in spec.security.grants.where(
      (grant) => grant.principal != RlsPrincipal.relationship,
    )) {
      grantsByOperation
          .putIfAbsent(grant.operation, () => [])
          .add(grant.principal);
    }
    for (final operation in spec.relationshipAccessOperations) {
      if (operation == RlsOperation.insert) {
        throw StateError('Relationship access cannot grant insert.');
      }
      grantsByOperation
          .putIfAbsent(operation, () => [])
          .add(RlsPrincipal.relationship);
    }
    final ownership = _ownershipReferenceExpression(
      spec,
      idFor: (field) => '${spec.tableName}.${field.columnName}',
      rowOwner: '${spec.tableName}.${spec.ownerField.columnName}',
    );
    for (final operation in RlsOperation.values) {
      final principals = grantsByOperation[operation];
      if (principals == null) continue;
      principals.sort(
        (a, b) => _rlsPrincipalCost(a).compareTo(_rlsPrincipalCost(b)),
      );
      final arms = [
        for (final principal in principals)
          _guardRlsWithReferenceAccess(
            spec,
            operation,
            principal == RlsPrincipal.relationship
                ? _relationshipPolicyExpression(
                    spec.tableName,
                    operation,
                    '${spec.tableName}.${spec.idField.columnName}',
                  )
                : ownership == null
                ? _principalExpression(spec, principal, operation: operation)
                : '(${_principalExpression(spec, principal, operation: operation)})'
                      ' and ($ownership)',
          ),
      ];
      final expression = arms.length == 1
          ? arms.single
          : arms.map((arm) => '($arm)').join(' or ');
      final policyName = '${spec.tableName}_${operation.name}';
      buffer
        ..writeln(
          'drop policy if exists $policyName on public.${spec.tableName};',
        )
        ..write(
          'create policy $policyName on public.${spec.tableName} '
          'for ${operation.name} to authenticated',
        );
      switch (operation) {
        case RlsOperation.select:
        case RlsOperation.delete:
          buffer.writeln(' using ($expression);');
        case RlsOperation.insert:
          buffer.writeln(' with check ($expression);');
        case RlsOperation.update:
          buffer.writeln(' using ($expression) with check ($expression);');
      }
    }
  }
  buffer
    ..writeln('revoke all on public.${spec.tableName} from anon;')
    ..writeln('revoke all on public.${spec.tableName} from authenticated;')
    ..writeln('grant select on public.${spec.tableName} to authenticated;');
}

String _activitySourceAccessExpression(
  EntitySpec source,
  String idExpression, {
  Set<RlsOperation> operations = const {
    RlsOperation.select,
    RlsOperation.update,
  },
  bool policy = false,
}) {
  final expressions = source.security.grants
      .where((grant) => operations.contains(grant.operation))
      .map(
        (grant) =>
            policy &&
                grant.operation == RlsOperation.select &&
                grant.principal == RlsPrincipal.collaborator
            ? _idSetProbe(
                idExpression,
                collaboratorIdsFunction(source.tableName),
              )
            : principalByIdExpression(
                source,
                grant.principal,
                idExpression,
                operation: grant.operation,
              ),
      )
      .toSet();
  if (operations.contains(RlsOperation.select) &&
      source.relationshipAccessOperations.contains(RlsOperation.select)) {
    expressions.add(
      policy
          ? _relationshipPolicyExpression(
              source.tableName,
              RlsOperation.select,
              idExpression,
            )
          : 'public.is_${source.tableName}_relationship_select($idExpression)',
    );
  }
  return expressions.isEmpty ? 'false' : expressions.join(' or ');
}

/// Relative cost of a grant's row check: column comparisons first, then
/// membership lookups, then relationship paths that walk links and lineages.
int _rlsPrincipalCost(RlsPrincipal principal) => switch (principal) {
  RlsPrincipal.authenticated => 0,
  RlsPrincipal.owner => 1,
  RlsPrincipal.participant => 2,
  RlsPrincipal.collaborator => 3,
  RlsPrincipal.reference => 4,
  RlsPrincipal.relationship => 5,
  RlsPrincipal.editor => 3,
};

String _guardRlsWithReferenceAccess(
  EntitySpec spec,
  RlsOperation operation,
  String grantedExpression,
) {
  if (!spec.security.guardsWithReferenceAccess(operation)) {
    return grantedExpression;
  }
  final access = _accessReferenceExpression(
    spec,
    idFor: (field) => '${spec.tableName}.${field.columnName}',
    policy: operation == RlsOperation.select,
  );
  return '($grantedExpression) and ($access)';
}

String _postgresDeleteAction(ReferenceDeleteAction action) => switch (action) {
  ReferenceDeleteAction.restrict => 'restrict',
  ReferenceDeleteAction.cascade => 'cascade',
  ReferenceDeleteAction.setNull => 'set null',
};

String _principalExpression(
  EntitySpec spec,
  RlsPrincipal principal, {
  required RlsOperation operation,
}) {
  final ownerColumn = spec.ownerField.columnName;
  return switch (principal) {
    RlsPrincipal.owner => '(select auth.uid()) = $ownerColumn',
    RlsPrincipal.participant =>
      spec.participantFields
          .map((field) => '(select auth.uid()) = ${field.columnName}')
          .join(' or '),
    RlsPrincipal.authenticated => '(select auth.uid()) is not null',
    RlsPrincipal.collaborator =>
      operation == RlsOperation.select &&
              (spec.security.collaboration?.hasAdditionalReadableStates ??
                  false)
          ? _collaborationViewerExpression(spec)
          : _collaborationExpression(
              spec,
              write: operation != RlsOperation.select,
            ),
    RlsPrincipal.reference =>
      operation == RlsOperation.insert
          ? _referenceInsertExpression(
              spec,
              idFor: (field) => '${spec.tableName}.${field.columnName}',
            )
          : _accessReferenceExpression(
              spec,
              idFor: (field) => '${spec.tableName}.${field.columnName}',
              write: operation != RlsOperation.select,
              policy: true,
            ),
    RlsPrincipal.relationship => _relationshipPolicyExpression(
      spec.tableName,
      operation,
      '${spec.tableName}.${spec.idField.columnName}',
    ),
    RlsPrincipal.editor => targetEditorByIdExpression(
      spec.editorTargetField!.reference!,
      '${spec.tableName}.${spec.editorTargetField!.columnName}',
    ),
  };
}

String _referenceInsertExpression(
  EntitySpec spec, {
  required String Function(FieldSpec field) idFor,
}) {
  final access = spec.accessReferenceFields.isEmpty
      ? _ownershipReferenceAccessExpression(spec, idFor: idFor, write: true)
      : _accessReferenceExpression(spec, idFor: idFor, write: true);
  if (spec.participantFields.isEmpty) return access;
  final self = spec.participantFields
      .map((field) => '(select auth.uid()) = ${idFor(field)}')
      .join(' or ');
  return '($access) and (${spec.participantFields.length == 1 ? self : '($self)'})';
}

/// Access derived from referenced targets. A [write] requires edit rights
/// wherever a target separates editors from read-only collaborators. A row
/// [policy] probes relationship reads as a set.
String _accessReferenceExpression(
  EntitySpec spec, {
  required String Function(FieldSpec field) idFor,
  bool write = false,
  bool policy = false,
}) {
  return spec.accessReferenceGroups
      .map((group) {
        final expression = group
            .map((field) {
              final reference = field.reference!;
              final id = idFor(field);
              final allowed = _targetReadableByIdExpression(
                reference,
                id,
                write: write,
                actsThrough: true,
                policy: policy,
              );
              return '($allowed)';
            })
            .join(' or ');
        return group.length == 1 ? expression : '($expression)';
      })
      .join(' and ');
}

String _ownershipReferenceAccessExpression(
  EntitySpec spec, {
  required String Function(FieldSpec field) idFor,
  bool write = false,
}) {
  final references = [
    for (final field in spec.ownershipReferenceFields)
      if (!write || field.ownerReferenceWritesThrough) field,
  ];
  if (references.isEmpty) return 'false';
  final expression = references
      .map((field) {
        final id = idFor(field);
        final readable = _targetReadableByIdExpression(
          field.reference!,
          id,
          write: write,
        );
        return field.nullable
            ? '($id is not null and ($readable))'
            : '($readable)';
      })
      .join(' or ');
  return references.length == 1 ? expression : '($expression)';
}

String _targetReadableByIdExpression(
  ReferenceSpec reference,
  String idExpression, {
  bool write = false,
  bool actsThrough = false,
  bool policy = false,
}) {
  // Seeing a target through a relationship never grants writing through it;
  // a write needs the relationship's update access.
  final relationshipOperation = write
      ? RlsOperation.update
      : RlsOperation.select;
  final expressions = reference.targetSelectPrincipals
      .where((principal) => !write || principal != RlsPrincipal.relationship)
      .map(
        (principal) => _targetPrincipalByIdExpression(
          reference,
          principal,
          idExpression,
          operation: relationshipOperation,
          write: write,
          policy: policy,
        ),
      )
      .toSet();
  // Whoever owns the target may always write through it.
  if (write) {
    expressions.add(
      'public.is_${reference.targetTableName}_owner($idExpression)',
    );
  }
  if (reference.targetRelationshipAccessOperations.contains(
    relationshipOperation,
  )) {
    expressions.add(
      policy
          ? _relationshipPolicyExpression(
              reference.targetTableName,
              relationshipOperation,
              idExpression,
            )
          : 'public.is_${reference.targetTableName}_relationship_'
                '${relationshipOperation.name}($idExpression)',
    );
  }
  // Relationship editors acting for the target's owner write through it.
  if (write && actsThrough && reference.targetActsThroughRelationship) {
    expressions.add(
      'public.is_${reference.targetTableName}_relationship_select('
      '$idExpression)',
    );
  }
  return expressions.isEmpty ? 'false' : expressions.join(' or ');
}

/// Whether the caller edits the target [idExpression] names without owning
/// it: as a member with edit permission, or through a relationship.
String targetEditorByIdExpression(
  ReferenceSpec reference,
  String idExpression,
) {
  final expressions = [
    if (reference.targetCollaboration?.separatesEditors ?? false)
      'public.is_${reference.targetTableName}_editor($idExpression)',
    if (reference.targetRelationshipAccessOperations.contains(
      RlsOperation.update,
    ))
      'public.is_${reference.targetTableName}_relationship_update('
          '$idExpression)',
  ];
  if (expressions.isEmpty) {
    throw StateError(
      '${reference.targetClassName} has no editors besides its owner.',
    );
  }
  return expressions.join(' or ');
}

String? _ownershipReferenceExpression(
  EntitySpec spec, {
  required String Function(FieldSpec field) idFor,
  required String rowOwner,
}) {
  final ownershipReferences = spec.ownershipReferenceFields;
  if (ownershipReferences.isEmpty) return null;
  final alternatives = ownershipReferences
      .map((ownershipReference) {
        final reference = ownershipReference.reference!;
        final id = idFor(ownershipReference);
        final equality =
            '$rowOwner = '
            '(select target.${reference.ownershipSourceColumnName} from '
            'public.${reference.targetTableName} target where '
            'target.${EntityConventions.idColumnName} = $id)';
        return ownershipReference.nullable
            ? '($id is not null and $equality)'
            : '($equality)';
      })
      .join(' or ');
  return ownershipReferences.length == 1 ? alternatives : '($alternatives)';
}

String _targetPrincipalByIdExpression(
  ReferenceSpec reference,
  RlsPrincipal principal,
  String idExpression, {
  RlsOperation operation = RlsOperation.select,
  bool write = false,
  bool policy = false,
}) => switch (principal) {
  RlsPrincipal.owner =>
    'public.is_${reference.targetTableName}_owner($idExpression)',
  RlsPrincipal.participant =>
    'public.is_${reference.targetTableName}_participant($idExpression)',
  RlsPrincipal.collaborator =>
    policy && !write && reference.targetCollaboration != null
        ? _idSetProbe(
            idExpression,
            collaboratorIdsFunction(reference.targetTableName),
          )
        : '${_collaboratorFunction(reference.targetTableName, reference.targetCollaboration, write: write)}'
              '($idExpression)',
  RlsPrincipal.reference =>
    'public.is_${reference.targetTableName}_reference($idExpression)',
  RlsPrincipal.relationship =>
    policy
        ? _relationshipPolicyExpression(
            reference.targetTableName,
            operation,
            idExpression,
          )
        : 'public.is_${reference.targetTableName}_relationship_${operation.name}('
              '$idExpression)',
  RlsPrincipal.authenticated =>
    'exists (select 1 from public.${reference.targetTableName} target '
        'where target.${EntityConventions.idColumnName} = $idExpression)',
  RlsPrincipal.editor =>
    'public.${targetEditorFunction(reference.targetTableName)}($idExpression)',
};

String _collaborationExpression(EntitySpec spec, {required bool write}) {
  final collaboration = spec.security.collaboration;
  if (collaboration == null) {
    throw StateError('A collaborator grant requires CollaborationAccess.');
  }
  final id = '${spec.tableName}.${spec.idField.columnName}';
  if (!write) return _idSetProbe(id, collaboratorIdsFunction(spec.tableName));
  return '${_collaboratorFunction(spec.tableName, collaboration, write: write)}'
      '($id)';
}

/// Collaborators read through membership; they write only as editors when
/// the collaboration separates editors from read-only members.
String _collaboratorFunction(
  String tableName,
  CollaborationSpec? collaboration, {
  required bool write,
}) => write && (collaboration?.separatesEditors ?? false)
    ? 'public.is_${tableName}_editor'
    : 'public.is_${tableName}_collaborator';

String _collaborationViewerExpression(EntitySpec spec) {
  final collaboration = spec.security.collaboration;
  if (collaboration == null || !collaboration.hasAdditionalReadableStates) {
    throw StateError(
      'A workflow viewer expression requires additional readable states.',
    );
  }
  return _idSetProbe(
    '${spec.tableName}.${spec.idField.columnName}',
    viewerIdsFunction(spec.tableName),
  );
}

String _rpcAuthorizationExpression(
  EntitySpec spec,
  RlsOperation operation,
  String idExpression,
) {
  final expressions = spec.security.grants
      .where((grant) => grant.operation == operation)
      .map(
        (grant) => principalByIdExpression(
          spec,
          grant.principal,
          idExpression,
          operation: operation,
        ),
      )
      .toSet();
  if (spec.relationshipAccessOperations.contains(operation)) {
    expressions.add(
      'public.is_${spec.tableName}_relationship_${operation.name}('
      '$idExpression)',
    );
  }
  final grants = expressions.isEmpty ? 'false' : expressions.join(' or ');
  if (!spec.security.guardsWithReferenceAccess(operation)) return grants;
  return '($grants) and '
      'public.is_${spec.tableName}_reference($idExpression)';
}

String _createAuthorizationExpression(
  EntitySpec spec,
  String patchExpression, {
  EntitySpec? activitySource,
}) {
  if (activitySource != null) {
    final subject = "($patchExpression ->> 'subjectId')::uuid";
    final owner = "($patchExpression ->> '${spec.ownerField.name}')::uuid";
    final actor = "($patchExpression ->> 'actorId')::uuid";
    final sourceOperation = "($patchExpression ->> 'sourceOperationId')::uuid";
    final sourceOwner =
        '(select source.${activitySource.ownerField.columnName} from '
        'public.${activitySource.tableName} source where '
        'source.${activitySource.idField.columnName} = $subject)';
    final provesSourceOperation =
        'exists (select 1 from public.local_entity_operation_receipts '
        'source_receipt '
        "where source_receipt.entity_type = '${activitySource.className}' "
        'and source_receipt.entity_id = $subject '
        'and source_receipt.user_id = $actor '
        'and source_receipt.operation_id = $sourceOperation)';
    return '($actor = auth.uid()) and ($owner = $sourceOwner) and '
        '($provesSourceOperation)';
  }
  final expressions = spec.security.grants
      .where((grant) => grant.operation == RlsOperation.insert)
      .map(
        (grant) => switch (grant.principal) {
          RlsPrincipal.owner =>
            "($patchExpression ->> '${spec.ownerField.name}')::uuid = auth.uid()",
          RlsPrincipal.participant => 'false',
          RlsPrincipal.authenticated => 'auth.uid() is not null',
          RlsPrincipal.collaborator => 'false',
          RlsPrincipal.relationship => 'false',
          RlsPrincipal.reference => _referenceInsertExpression(
            spec,
            idFor: (field) => "($patchExpression ->> '${field.name}')::uuid",
          ),
          RlsPrincipal.editor => targetEditorByIdExpression(
            spec.editorTargetField!.reference!,
            "($patchExpression ->> '${spec.editorTargetField!.name}')::uuid",
          ),
        },
      )
      .toSet();
  final grants = expressions.isEmpty ? 'false' : expressions.join(' or ');
  final ownership = _ownershipReferenceExpression(
    spec,
    idFor: (field) => "($patchExpression ->> '${field.name}')::uuid",
    rowOwner: "($patchExpression ->> '${spec.ownerField.name}')::uuid",
  );
  return ownership == null ? grants : '($grants) and ($ownership)';
}

String _patchKeyValidation(
  EntitySpec spec,
  Iterable<FieldSpec> mutable,
  Set<FieldSpec> commandFields,
) {
  String array(Iterable<FieldSpec> fields) {
    final names = fields.map((field) => "'${field.name}'").join(', ');
    return names.isEmpty ? 'array[]::text[]' : 'array[$names]::text[]';
  }

  final patchFields = array(mutable);
  final deleteFields = array(commandFields);
  final sections = <String>[];
  if (spec.canUpdate) {
    sections.add('''
  if p_operation = 'patch' and exists (
    select 1 from jsonb_object_keys(p_patch) key where not (key = any($patchFields))
  ) then
    raise exception 'Patch contains a forbidden field' using errcode = '22023';
  end if;''');
  }
  if (spec.canDelete) {
    sections.add(
      '''
  if p_operation = 'delete' and exists (
    select 1 from jsonb_object_keys(p_patch) key where not (key = any($deleteFields))
  ) then
    raise exception 'Delete contains a forbidden field' using errcode = '22023';
  end if;
  ${commandFields.isEmpty ? '' : "if p_operation = 'delete' and (select count(*) from jsonb_object_keys(p_patch)) <> 1 then\n    raise exception 'Delete requires exactly one command field' using errcode = '22023';\n  end if;"}''',
    );
  }
  return sections.join('\n');
}

String _orderScopePatchExpression(EntitySpec spec) {
  final fields = spec.orderScopeFields;
  if (fields.isEmpty) return "'root'";
  if (!spec.usesEncodedOrderScopeKey) {
    return "current_operation -> 'patch' ->> '${fields.single.name}'";
  }
  return 'jsonb_build_array(${fields.map((field) => "current_operation -> 'patch' -> '${field.name}'").join(', ')})::text';
}

String _orderScopeRowExpression(EntitySpec spec, String? alias) {
  final fields = spec.orderScopeFields;
  if (fields.isEmpty) return "'root'";
  final prefix = alias == null ? '' : '$alias.';
  if (!spec.usesEncodedOrderScopeKey) {
    return '$prefix${fields.single.columnName}::text';
  }
  return 'jsonb_build_array(${fields.map((field) => '$prefix${field.columnName}').join(', ')})::text';
}

String _orderScopeRowJsonExpression(EntitySpec spec, String alias) {
  final fields = spec.orderScopeFields;
  if (fields.isEmpty) return "'{}'::jsonb";
  return 'jsonb_build_object(${fields.map((field) => "'${field.name}', $alias.${field.columnName}").join(', ')})';
}

String _orderScopeRowsMatch(
  EntitySpec spec, {
  required String left,
  required String right,
}) => spec.orderScopeFields
    .map(
      (field) =>
          '$left.${field.columnName} is not distinct from '
          '$right.${field.columnName}',
    )
    .join(' and ');

String _orderScopeRowMatchesCreatePatch(EntitySpec spec, String alias) => spec
    .orderScopeFields
    .map(
      (field) =>
          '$alias.${field.columnName} is not distinct from '
          '(${_jsonCast("current_operation -> 'patch' -> '${field.name}'", field)})',
    )
    .join(' and ');

String _orderScopeTransferKeyExpression(EntitySpec spec) {
  final transferNames = spec.orderScopeTransferFields
      .map((field) => field.name)
      .toSet();
  return 'jsonb_build_array(${spec.orderScopeFields.map((field) => transferNames.contains(field.name) ? "current_operation -> 'patch' -> 'targetScope' -> '${field.name}'" : 'canonical.${field.columnName}').join(', ')})::text';
}

String _orderScopeTransferJsonExpression(EntitySpec spec) {
  final transferNames = spec.orderScopeTransferFields
      .map((field) => field.name)
      .toSet();
  return 'jsonb_build_object(${spec.orderScopeFields.map((field) => "'${field.name}', ${transferNames.contains(field.name) ? _jsonCast("current_operation -> 'patch' -> 'targetScope' -> '${field.name}'", field) : 'canonical.${field.columnName}'}").join(', ')})';
}

String _orderHierarchyPartitionLockExpression(EntitySpec spec) {
  final transferNames = spec.orderScopeTransferFields
      .map((field) => field.name)
      .toSet();
  final fixedPartitionFields = spec.orderScopeFields
      .where((field) => !transferNames.contains(field.name))
      .toList(growable: false);
  if (fixedPartitionFields.isEmpty) {
    return "'${spec.className}:hierarchy'";
  }
  final values = fixedPartitionFields
      .map((field) => 'canonical.${field.columnName}')
      .join(', ');
  return "'${spec.className}:hierarchy:' || "
      'jsonb_build_array($values)::text';
}

String _orderScopeRowMatchesTransferTarget(EntitySpec spec, String alias) {
  final transferNames = spec.orderScopeTransferFields
      .map((field) => field.name)
      .toSet();
  return spec.orderScopeFields
      .map(
        (field) =>
            '$alias.${field.columnName} is not distinct from '
            '${transferNames.contains(field.name) ? '(${_jsonCast("current_operation -> 'patch' -> 'targetScope' -> '${field.name}'", field)})' : 'canonical.${field.columnName}'}',
      )
      .join(' and ');
}

String _orderTransferJsonTypeCheck(FieldSpec field) {
  final type = switch (field.sqlType) {
    SqlType.boolean => 'boolean',
    SqlType.integer || SqlType.real => 'number',
    SqlType.text ||
    SqlType.uuid ||
    SqlType.date ||
    SqlType.timestampWithTimeZone => 'string',
  };
  final expression =
      "current_operation -> 'patch' -> 'targetScope' -> '${field.name}'";
  return field.nullable
      ? "jsonb_typeof($expression) not in ('$type', 'null')"
      : "jsonb_typeof($expression) <> '$type'";
}

String _pushOperationRoutingSql(
  EntitySpec spec, {
  EntitySpec? activitySource,
  ActiveRelationshipCollectionSpec? activeRelationship,
  required String createColumns,
  required String createValues,
  required String createFieldNames,
  required String createRequiredFieldNames,
}) {
  final createOrderScopeKey = !spec.hasOrderedCapability
      ? ''
      : _orderScopePatchExpression(spec);
  final storedOrderScopeKey = !spec.hasOrderedCapability
      ? ''
      : _orderScopeRowExpression(spec, 'candidate');
  final createOrderScopeLock = !spec.hasOrderedCapability
      ? ''
      : '''      order_scope_key := $createOrderScopeKey;
      perform pg_advisory_xact_lock(
        hashtextextended('${spec.className}:' || order_scope_key, 0)
      );
      insert into public.local_entity_order_scopes (entity_type, scope_key)
      values ('${spec.className}', order_scope_key)
      on conflict (entity_type, scope_key) do nothing;''';
  final createOrderScopeAdvance = !spec.hasOrderedCapability
      ? ''
      : '''      update public.local_entity_order_scopes
      set version = version + 1
      where entity_type = '${spec.className}' and scope_key = order_scope_key
      returning version into current_order_scope_version;''';
  final createOrderedIntent = !spec.hasOrderedCapability
      ? ''
      : _orderedCreateIntentSql(spec);
  final orderedMembershipPrelude =
      !spec.hasOrderedCapability || !spec.hasStateMutations
      ? ''
      : '''      if current_operation -> 'patch' ?| array[${spec.orderMembershipConditions.map((condition) => "'${condition.$1.name}'").join(', ')}] then
        if current_operation ->> 'operation' = 'delete'
           and not (${_rpcAuthorizationExpression(spec, RlsOperation.delete, "(current_operation ->> 'entityId')::uuid")}) then
          raise exception 'Entity access denied' using errcode = '42501';
        end if;
        if current_operation ->> 'operation' = 'patch'
           and not (${_rpcAuthorizationExpression(spec, RlsOperation.update, "(current_operation ->> 'entityId')::uuid")}) then
          raise exception 'Entity access denied' using errcode = '42501';
        end if;
        select $storedOrderScopeKey,
               (${_orderMembershipSql(spec, 'candidate')}) <>
                 (${_orderMembershipPatchSql(spec, 'candidate')})
        into order_scope_key, order_scope_membership_changed
        from public.${spec.tableName} candidate
        where candidate.${spec.idField.columnName} =
          (current_operation ->> 'entityId')::uuid;
        if not found then
          raise exception 'Entity not found' using errcode = 'P0002';
        end if;
        if order_scope_membership_changed then
          perform pg_advisory_xact_lock(
            hashtextextended('${spec.className}:' || order_scope_key, 0)
          );
          insert into public.local_entity_order_scopes (entity_type, scope_key)
          values ('${spec.className}', order_scope_key)
          on conflict (entity_type, scope_key) do nothing;
          select scope.version into current_order_scope_version
          from public.local_entity_order_scopes scope
          where scope.entity_type = '${spec.className}'
            and scope.scope_key = order_scope_key
          for update;
        end if;
      end if;''';
  final orderedMembershipAdvance =
      !spec.hasOrderedCapability || !spec.hasStateMutations
      ? ''
      : '''      if order_scope_membership_changed then
        update public.local_entity_order_scopes
        set version = version + 1
        where entity_type = '${spec.className}' and scope_key = order_scope_key
        returning version into current_order_scope_version;
      end if;''';
  final branches = <(String, String)>[];
  if (spec.canCreate) {
    branches.add((
      "current_operation ->> 'operation' = 'create'",
      '''      if exists (select 1 from jsonb_object_keys(current_operation -> 'patch') key
          where not (key = any(array[$createFieldNames]::text[])))
          or not ((current_operation -> 'patch') ?& array[$createRequiredFieldNames])${spec.hasOrderedCapability ? "\n          or (not (current_operation ? 'orderedCreate') and not ((current_operation -> 'patch') ? '${spec.orderRankField!.name}'))" : ''} then
        raise exception 'Create contains missing or forbidden fields' using errcode = '22023';
      end if;
      if (current_operation -> 'patch' ->> '${spec.idField.name}')::uuid
          <> (current_operation ->> 'entityId')::uuid then
        raise exception 'Create entity ID mismatch' using errcode = '22023';
      end if;
      if not (${_createAuthorizationExpression(spec, "current_operation -> 'patch'", activitySource: activitySource)}) then
        raise exception 'Create access denied' using errcode = '42501';
      end if;
${!spec.hasOwnershipReference && activitySource == null ? "      if (current_operation -> 'patch' ->> '${spec.ownerField.name}')::uuid\n          <> auth.uid() then\n        raise exception 'Owner must match authenticated user' using errcode = '42501';\n      end if;" : ''}
${[_initialStateValidationSql(spec, "current_operation -> 'patch'", indent: '      '), _actionInitialStateValidationSql(spec, "current_operation -> 'patch'", indent: '      '), _foreignInitialValueValidationSql(spec, "current_operation -> 'patch'", indent: '      '), _referenceValidation(spec, "current_operation -> 'patch'", rowOwnerExpression: "(current_operation -> 'patch' ->> '${spec.ownerField.name}')::uuid", indent: '      '), _workflowMembershipCreateValidationSql(spec, "current_operation -> 'patch'", indent: '      ')].where((section) => section.isNotEmpty).join('\n')}
${_convergentCreateSql(spec, '''${createOrderScopeLock.isEmpty ? '' : '$createOrderScopeLock\n'}${createOrderedIntent.isEmpty ? '' : '$createOrderedIntent\n'}      insert into public.${spec.tableName} ($createColumns)
      values ($createValues) returning * into canonical;${createOrderScopeAdvance.isEmpty ? '' : '\n$createOrderScopeAdvance'}''')}''',
    ));
  }
  if (spec.canCommand || activeRelationship != null) {
    branches.add((
      "current_operation ->> 'operation' = 'command'",
      _semanticCommandSql(spec, activeRelationship: activeRelationship),
    ));
  }
  if (spec.hasStateMutations) {
    final operations = [
      if (spec.canUpdate) "'patch'",
      if (spec.canDelete) "'delete'",
    ].join(', ');
    branches.add((
      "current_operation ->> 'operation' in ($operations)",
      '''${orderedMembershipPrelude.isEmpty ? '' : '$orderedMembershipPrelude\n'}      canonical := public.apply_${spec.tableName}_patch(
        (current_operation ->> 'entityId')::uuid,
        (current_operation ->> 'baseServerVersion')::bigint,
        current_operation ->> 'operation',
        current_operation -> 'patch');${orderedMembershipAdvance.isEmpty ? '' : '\n$orderedMembershipAdvance'}''',
    ));
  }
  if (branches.isEmpty) {
    throw StateError(
      '${spec.className} has no client operations and does not need a push RPC.',
    );
  }

  final buffer = StringBuffer();
  for (final (index, branch) in branches.indexed) {
    buffer
      ..writeln("    ${index == 0 ? 'if' : 'elsif'} ${branch.$1} then")
      ..writeln(branch.$2);
  }
  buffer.writeln('    end if;');
  return buffer.toString().trimRight();
}

/// Wraps [insert], the create's insert and its ordering, so a create of a
/// convergent entity meeting the row its identity already names is accepted
/// as that row instead of inserting it again. The row must have the same
/// owner and unique key; any other row under that identity stays taken.
///
/// A UUIDv5 identity of an entity with a [DerivedIdentitySpec] must be the
/// one its key derives, so no account can take another's derived identity
/// first. Random identities of older clients keep the ordinary create.
String _convergentCreateSql(EntitySpec spec, String insert) {
  if (!spec.convergentCreates) return insert;
  final identity = spec.identity == null ? null : ResolvedIdentity.of(spec);
  final derivation = identity == null
      ? ''
      : '''      if uuid_extract_version((current_operation ->> 'entityId')::uuid) = 5
          and (current_operation ->> 'entityId')::uuid is distinct from ${identity.sqlFunction}(${[for (final column in identity.sqlColumns) _jsonCast("current_operation -> 'patch' -> '${column.name}'", column)].join(', ')}) then
        raise exception 'Create identity does not derive from its key' using errcode = '22023';
      end if;
''';
  final keyFields = <FieldSpec>[
    spec.ownerField,
    for (final index in spec.postgresIndexes)
      if (index.unique && index.condition == null)
        for (final name in index.fieldNames)
          spec.fields.singleWhere((field) => field.name == name),
  ];
  final matches = {
    for (final field in keyFields)
      'canonical.${field.columnName} is not distinct from '
          "(${_jsonCast("current_operation -> 'patch' -> '${field.name}'", field)})",
  }.join('\n          and ');
  final indentedInsert = insert
      .split('\n')
      .map((line) => line.isEmpty ? line : '  $line')
      .join('\n');
  return '''$derivation      perform pg_advisory_xact_lock(
        hashtextextended('${spec.className}:' || (current_operation ->> 'entityId'), 0)
      );
      select * into canonical from public.${spec.tableName}
      where ${spec.idField.columnName} = (current_operation ->> 'entityId')::uuid;
      converged := found;
      if converged and not ($matches) then
        raise exception 'Create identity is taken' using errcode = '23505';
      end if;
      if not converged then
$indentedInsert
      end if;''';
}

String _collaborationCommandSql(EntitySpec spec) {
  final collaboration = spec.security.collaboration;
  if (collaboration == null || !collaboration.isDirect) {
    return "      raise exception 'Entity has no collaboration commands' using errcode = '22023';";
  }
  final ownerColumn = spec.ownerField.columnName;
  final activeColumn = collaboration.activeField!;
  return '''
      if current_operation ->> 'commandName' <> 'setCollaborator' then
        raise exception 'Unsupported command' using errcode = '22023';
      end if;
      if exists (
        select 1 from jsonb_object_keys(current_operation -> 'patch') key
        where not (key = any(array['userId', 'active']::text[]))
      ) or not ((current_operation -> 'patch') ?& array['userId', 'active']) then
        raise exception 'Collaboration command has invalid fields' using errcode = '22023';
      end if;
      if jsonb_typeof(current_operation -> 'patch' -> 'userId') <> 'string'
         or jsonb_typeof(current_operation -> 'patch' -> 'active') <> 'boolean' then
        raise exception 'Collaboration command has invalid field types' using errcode = '22023';
      end if;
      if not public.is_${spec.tableName}_owner(
        (current_operation ->> 'entityId')::uuid
      ) then
        raise exception 'Only the owner can manage collaborators' using errcode = '42501';
      end if;
      select * into canonical from public.${spec.tableName}
      where ${spec.idField.columnName} = (current_operation ->> 'entityId')::uuid
      for update;
      if not found then
        raise exception 'Entity not found' using errcode = 'P0002';
      end if;
      if (current_operation -> 'patch' ->> 'userId')::uuid = canonical.$ownerColumn then
        raise exception 'Owner cannot be added as collaborator' using errcode = '22023';
      end if;
      insert into public.${collaboration.membershipTable} (
        ${collaboration.entityForeignKey},
        ${collaboration.userForeignKey},
        $activeColumn
      ) values (
        canonical.${spec.idField.columnName},
        (current_operation -> 'patch' ->> 'userId')::uuid,
        (current_operation -> 'patch' ->> 'active')::boolean
      )
      on conflict (${collaboration.entityForeignKey}, ${collaboration.userForeignKey})
      do update set $activeColumn = excluded.$activeColumn;
      delete from public.local_entity_changes
      where entity_type = '${spec.className}'
        and entity_id = canonical.${spec.idField.columnName}
        and audience_user_id = (current_operation -> 'patch' ->> 'userId')::uuid;
      insert into public.local_entity_changes (
        entity_type,
        entity_id,
        owner_id,
        server_version,
        operation_id,
        audience_user_id,
        is_revocation,
        record
      ) values (
        '${spec.className}',
        canonical.${spec.idField.columnName},
        canonical.$ownerColumn,
        canonical.${spec.serverVersionField.columnName},
        operation_uuid,
        (current_operation -> 'patch' ->> 'userId')::uuid,
        not (current_operation -> 'patch' ->> 'active')::boolean,
        to_jsonb(canonical)
      );''';
}

String _orderedCreateIntentSql(EntitySpec spec) {
  final rank = spec.orderRankField!;
  final memberScopeCheck = spec.hasRootOrderScope
      ? ''
      : ' and ${_orderScopeRowMatchesCreatePatch(spec, 'member')}';
  final maximum = GeneratedOrderRanks.upperBoundaryValue;
  final indexedRecovery = _orderedIndexedWindowRecoverySql(
    spec,
    placementExpression: "current_operation -> 'orderedCreate' ->> 'placement'",
    memberScopeCheck: memberScopeCheck,
    excludeEntity: false,
    supportsAnchor: false,
    maximum: maximum,
  );
  final boundedRecovery =
      '''
          with ordered_scope as (
            select
              member.${spec.idField.columnName} as member_id,
              row_number() over (
                order by member.${rank.columnName},
                         member.${spec.idField.columnName}
              ) as position,
              count(*) over () as scope_size
            from public.${spec.tableName} member
            where ${_orderMembershipSql(spec, 'member')}$memberScopeCheck
          ), rebalanced as (
            select
              member_id,
              trunc(
                ($maximum::numeric * position::numeric) /
                (scope_size::numeric + 1)
              ) as next_rank
            from ordered_scope
          )
          update public.${spec.tableName} member
          set ${rank.columnName} = lpad(rebalanced.next_rank::text, 78, '0'),
              ${spec.serverVersionField.columnName} =
                member.${spec.serverVersionField.columnName} + 1
          from rebalanced
          where member.${spec.idField.columnName} = rebalanced.member_id;
          if current_operation -> 'orderedCreate' ->> 'placement' = 'first' then
            lower_order_rank := 0;
            select member.${rank.columnName}::numeric into upper_order_rank
            from public.${spec.tableName} member
            where ${_orderMembershipSql(spec, 'member')}$memberScopeCheck
            order by member.${rank.columnName}, member.${spec.idField.columnName}
            limit 1;
          else
            upper_order_rank := $maximum::numeric;
            select member.${rank.columnName}::numeric into lower_order_rank
            from public.${spec.tableName} member
            where ${_orderMembershipSql(spec, 'member')}$memberScopeCheck
            order by member.${rank.columnName} desc,
                     member.${spec.idField.columnName} desc
            limit 1;
          end if;
          next_order_rank := trunc((lower_order_rank + upper_order_rank) / 2);
          if next_order_rank <= lower_order_rank
             or next_order_rank >= upper_order_rank then
            raise exception 'Ordered scope rank rebalance failed'
              using errcode = 'P0001';
          end if;''';
  final recovery = spec.cardinality == Cardinality.unbounded
      ? _indentSql(indexedRecovery, 10)
      : boundedRecovery;
  return '''      if current_operation ? 'orderedCreate' then
        if jsonb_typeof(current_operation -> 'orderedCreate') <> 'object' then
          raise exception 'Ordered create intent must be an object'
            using errcode = '22023';
        end if;
        if exists (
          select 1
          from jsonb_object_keys(current_operation -> 'orderedCreate') key
          where not (key = any(array['placement', 'scopeBaseVersion']::text[]))
        ) or not ((current_operation -> 'orderedCreate') ?&
            array['placement', 'scopeBaseVersion']) then
          raise exception 'Ordered create intent has invalid fields'
            using errcode = '22023';
        end if;
        if jsonb_typeof(current_operation -> 'orderedCreate' -> 'placement') <>
              'string'
           or current_operation -> 'orderedCreate' ->> 'placement'
              not in ('first', 'last')
           or jsonb_typeof(
                current_operation -> 'orderedCreate' -> 'scopeBaseVersion'
              ) <> 'number'
           or (current_operation -> 'orderedCreate' ->>
                'scopeBaseVersion')::bigint < 0 then
          raise exception 'Ordered create intent has invalid field types'
            using errcode = '22023';
        end if;
        select scope.version into current_order_scope_version
        from public.local_entity_order_scopes scope
        where scope.entity_type = '${spec.className}'
          and scope.scope_key = order_scope_key
        for update;
        if (current_operation -> 'orderedCreate' ->>
              'scopeBaseVersion')::bigint > current_order_scope_version then
          raise exception 'Ordered scope base version is ahead of the server'
            using errcode = '22023';
        end if;
        if current_operation -> 'orderedCreate' ->> 'placement' = 'first' then
          lower_order_rank := 0;
          select member.${rank.columnName}::numeric into upper_order_rank
          from public.${spec.tableName} member
          where ${_orderMembershipSql(spec, 'member')}$memberScopeCheck
          order by member.${rank.columnName}, member.${spec.idField.columnName}
          limit 1;
          if not found then
            upper_order_rank := $maximum::numeric;
          end if;
        else
          upper_order_rank := $maximum::numeric;
          select member.${rank.columnName}::numeric into lower_order_rank
          from public.${spec.tableName} member
          where ${_orderMembershipSql(spec, 'member')}$memberScopeCheck
          order by member.${rank.columnName} desc,
                   member.${spec.idField.columnName} desc
          limit 1;
          if not found then
            lower_order_rank := 0;
          end if;
        end if;
        next_order_rank := trunc((lower_order_rank + upper_order_rank) / 2);
        if next_order_rank <= lower_order_rank
           or next_order_rank >= upper_order_rank then
$recovery
        end if;
        current_operation := jsonb_set(
          current_operation,
          '{patch,${rank.name}}',
          to_jsonb(lpad(next_order_rank::text, 78, '0')),
          true
        );
      end if;''';
}

String _orderMembershipSql(EntitySpec spec, [String? alias]) => [
  for (final (field, value) in spec.orderMembershipConditions)
    _orderMembershipFieldSql(field, value, alias),
].join(' and ');

String _orderMembershipPatchSql(EntitySpec spec, String alias) => [
  for (final (field, value) in spec.orderMembershipConditions)
    '''case
      when current_operation -> 'patch' ? '${field.name}' then
        ${_orderMembershipPatchValueSql(field, value)}
      else ${_orderMembershipFieldSql(field, value, alias)}
    end''',
].join(' and ');

String _orderMembershipFieldSql(FieldSpec field, Object? value, String? alias) {
  final column = '${alias == null ? '' : '$alias.'}${field.columnName}';
  return switch (value) {
    null => '$column is null',
    true => '$column is true',
    false => '$column is false',
    _ => throw StateError(
      'Ordered membership currently supports null and boolean conditions.',
    ),
  };
}

String _orderMembershipPatchValueSql(FieldSpec field, Object? value) {
  final patch = "current_operation -> 'patch' -> '${field.name}'";
  return switch (value) {
    null => "$patch = 'null'::jsonb",
    true => "$patch = 'true'::jsonb",
    false => "$patch = 'false'::jsonb",
    _ => throw StateError(
      'Ordered membership currently supports null and boolean conditions.',
    ),
  };
}

String _orderedIndexedWindowRecoverySql(
  EntitySpec spec, {
  required String placementExpression,
  required String memberScopeCheck,
  required bool excludeEntity,
  required bool supportsAnchor,
  required String maximum,
}) {
  final rank = spec.orderRankField!;
  final excluded = excludeEntity
      ? '''
      and member.${spec.idField.columnName} <>
          (current_operation ->> 'entityId')::uuid'''
      : '';
  final rightAnchor = !supportsAnchor
      ? ''
      : '''
      and ($placementExpression <> 'before' or
        (member.${rank.columnName}, member.${spec.idField.columnName}) >=
        (lpad(anchor_order_rank::text, 78, '0'),
         (current_operation -> 'patch' ->> 'anchorId')::uuid))''';
  final leftAnchor = !supportsAnchor
      ? ''
      : '''
      and ($placementExpression <> 'after' or
        (member.${rank.columnName}, member.${spec.idField.columnName}) <=
        (lpad(anchor_order_rank::text, 78, '0'),
         (current_operation -> 'patch' ->> 'anchorId')::uuid))''';
  return '''rebalance_window_size := 8;
loop
  if $placementExpression in ('first', 'before') then
    with limited as materialized (
      select member.${spec.idField.columnName} as member_id,
             member.${rank.columnName}::numeric as member_rank
      from public.${spec.tableName} member
      where ${_orderMembershipSql(spec, 'member')}$memberScopeCheck$excluded$rightAnchor
      order by member.${rank.columnName}, member.${spec.idField.columnName}
      limit rebalance_window_size + 1
    ), candidates as (
      select limited.*,
             row_number() over (order by member_rank, member_id) as position
      from limited
    )
    select
      coalesce(
        array_agg(member_id order by position)
          filter (where position <= rebalance_window_size),
        '{}'::uuid[]
      ),
      max(member_rank) filter (where position = rebalance_window_size + 1),
      bool_or(position = rebalance_window_size + 1)
    into rebalance_member_ids, rebalance_outside_rank,
         rebalance_has_outside
    from candidates;
    rebalance_upper_rank := coalesce(
      rebalance_outside_rank,
      $maximum::numeric
    );
    rebalance_lower_rank := lower_order_rank;
  else
    with limited as materialized (
      select member.${spec.idField.columnName} as member_id,
             member.${rank.columnName}::numeric as member_rank
      from public.${spec.tableName} member
      where ${_orderMembershipSql(spec, 'member')}$memberScopeCheck$excluded$leftAnchor
      order by member.${rank.columnName} desc,
               member.${spec.idField.columnName} desc
      limit rebalance_window_size + 1
    ), candidates as (
      select limited.*,
             row_number() over (order by member_rank desc, member_id desc)
               as position
      from limited
    )
    select
      coalesce(
        array_agg(member_id order by position desc)
          filter (where position <= rebalance_window_size),
        '{}'::uuid[]
      ),
      max(member_rank) filter (where position = rebalance_window_size + 1),
      bool_or(position = rebalance_window_size + 1)
    into rebalance_member_ids, rebalance_outside_rank,
         rebalance_has_outside
    from candidates;
    rebalance_lower_rank := coalesce(rebalance_outside_rank, 0);
    rebalance_upper_rank := upper_order_rank;
  end if;
  rebalance_member_count := coalesce(cardinality(rebalance_member_ids), 0);
  rebalance_step := trunc(
    (rebalance_upper_rank - rebalance_lower_rank) /
    (rebalance_member_count + 2)::numeric
  );
  if rebalance_step > 0 then
    with positioned as (
      select unnested.member_id, unnested.ordinality::numeric as position
      from unnest(rebalance_member_ids) with ordinality
        as unnested(member_id, ordinality)
    )
    update public.${spec.tableName} member
    set ${rank.columnName} = lpad((
          rebalance_lower_rank + rebalance_step *
          (positioned.position + case
            when $placementExpression in ('first', 'before') then 1
            else 0
          end)
        )::text, 78, '0'),
        ${spec.serverVersionField.columnName} =
          member.${spec.serverVersionField.columnName} + 1
    from positioned
    where member.${spec.idField.columnName} = positioned.member_id;
    next_order_rank := rebalance_lower_rank + rebalance_step *
      case
        when $placementExpression in ('first', 'before') then 1
        else rebalance_member_count + 1
      end;
    exit;
  end if;
  if not coalesce(rebalance_has_outside, false) then
    raise exception 'Ordered indexed rank window cannot be allocated'
      using errcode = 'P0001';
  end if;
  if rebalance_window_size > 1073741823 then
    raise exception 'Ordered indexed rank window exceeds supported size'
      using errcode = 'P0001';
  end if;
  rebalance_window_size := rebalance_window_size * 2;
end loop;''';
}

String _semanticCommandSql(
  EntitySpec spec, {
  ActiveRelationshipCollectionSpec? activeRelationship,
}) {
  if (spec.canCollaborate &&
      !spec.hasOrderedCapability &&
      activeRelationship == null) {
    return _collaborationCommandSql(spec);
  }
  final branches = <String>[];
  if (spec.canCollaborate) {
    branches.add(
      "if current_operation ->> 'commandName' = 'setCollaborator' then\n"
      '${_indentSql(_collaborationCommandSql(spec), 2)}',
    );
  }
  if (spec.hasOrderedCapability) {
    branches.add(
      "${branches.isEmpty ? 'if' : 'elsif'} current_operation ->> "
      "'commandName' = 'moveInOrder' then\n"
      '${_indentSql(_orderedMoveCommandSql(spec), 2)}',
    );
    if (spec.orderScopeTransferAction != null) {
      branches.add(
        "elsif current_operation ->> 'commandName' = 'transferInOrder' then\n"
        '${_indentSql(_orderedTransferCommandSql(spec), 2)}',
      );
    }
    if (spec.cardinality == Cardinality.bounded) {
      branches.add(
        "elsif current_operation ->> 'commandName' = 'reorder' then\n"
        '${_indentSql(_orderedReorderCommandSql(spec), 2)}',
      );
    }
  }
  if (activeRelationship != null) {
    branches.add(
      "${branches.isEmpty ? 'if' : 'elsif'} current_operation ->> "
      "'commandName' = 'replaceRelationship' then\n"
      '${_indentSql(_relationshipReplaceCommandSql(activeRelationship), 2)}',
    );
  }
  if (branches.isEmpty) {
    return "      raise exception 'Entity has no semantic commands' using errcode = '22023';";
  }
  return '''
      ${branches.join('\n      ')}
      else
        raise exception 'Unsupported command' using errcode = '22023';
      end if;''';
}

String _relationshipReplaceCommandSql(
  ActiveRelationshipCollectionSpec collection,
) {
  final spec = collection.linkEntity;
  final source = collection.sourceEntity;
  final target = collection.targetEntity;
  final relationship = collection.relationship;
  final sourceField = relationship.sourceReference;
  final targetField = relationship.targetReference;
  final activeField = relationship.activeField;
  final deletedAt = spec.deletedAtField!;
  final updatedAt = spec.fields.where((field) => field.autoUpdated).firstOrNull;
  final id = spec.idField;
  final owner = spec.ownerField;
  final version = spec.serverVersionField;
  final rank = spec.orderRankField;
  final ordered = collection.linkEntity.hasOrderedCapability;
  // A personal relationship replaces the caller's own links alone.
  final personal = relationship.personal;
  final mine = personal
      ? '\n      and member.${owner.columnName} = auth.uid()'
      : '';
  final memberOrder = ordered
      ? 'member.${rank!.columnName}, member.${id.columnName}'
      : 'member.${id.columnName}';
  final baseComparison = ordered
      ? '''coalesce((
    select array_agg(member.${id.columnName} order by $memberOrder)
    from public.${spec.tableName} member
    where member.${sourceField.columnName} =
      (current_operation -> 'patch' ->> 'sourceId')::uuid
      and member.${activeField.columnName}
      and member.${deletedAt.columnName} is null$mine
  ), array[]::uuid[]) <> array(
    select value::uuid
    from jsonb_array_elements_text(
      current_operation -> 'patch' -> 'baseActiveLinkIds'
    )
  )'''
      : '''exists (
    with current_members as (
      select member.${id.columnName} as link_id
      from public.${spec.tableName} member
      where member.${sourceField.columnName} =
        (current_operation -> 'patch' ->> 'sourceId')::uuid
        and member.${activeField.columnName}
        and member.${deletedAt.columnName} is null$mine
    ), base_members as (
      select value::uuid as link_id
      from jsonb_array_elements_text(
        current_operation -> 'patch' -> 'baseActiveLinkIds'
      )
    )
    select 1 from current_members
    full outer join base_members using (link_id)
    where current_members.link_id is null or base_members.link_id is null
  )''';
  final sourceId = "(current_operation -> 'patch' ->> 'sourceId')::uuid";
  final requestedCte = '''requested as (
    select
      (member ->> 'linkId')::uuid as link_id,
      (member ->> 'targetId')::uuid as target_id,
      ordinality::numeric as position,
      jsonb_array_length(
        current_operation -> 'patch' -> 'activeMembers'
      )::numeric as scope_size
    from jsonb_array_elements(
      current_operation -> 'patch' -> 'activeMembers'
    ) with ordinality as entries(member, ordinality)
  )''';
  final rankValue = ordered
      ? "lpad(trunc((${GeneratedOrderRanks.upperBoundaryValue}::numeric * requested.position) / (requested.scope_size + 1))::text, 78, '0')"
      : null;
  final updateAssignments = <String>[
    '${activeField.columnName} = true',
    if (rank != null) '${rank.columnName} = $rankValue',
    if (updatedAt != null) '${updatedAt.columnName} = now()',
    '${version.columnName} = member.${version.columnName} + 1',
  ].join(',\n    ');
  final insertColumns = <String>[
    id.columnName,
    owner.columnName,
    sourceField.columnName,
    targetField.columnName,
    activeField.columnName,
    if (rank != null) rank.columnName,
    version.columnName,
  ];
  final linkOwner = personal
      ? 'auth.uid()'
      : 'source.${source.ownerField.columnName}';
  final insertValues = <String>[
    'requested.link_id',
    linkOwner,
    sourceId,
    'requested.target_id',
    'true',
    if (rank != null) rankValue!,
    '1',
  ];
  final createPatch =
      '''jsonb_build_object(
          '${id.name}', requested.link_id::text,
          '${owner.name}', $linkOwner::text,
          '${sourceField.name}', $sourceId::text,
          '${targetField.name}', requested.target_id::text,
          '${activeField.name}', true
        )''';
  final createAuthorization = _createAuthorizationExpression(spec, createPatch);
  final existingAuthorization = _rpcAuthorizationExpression(
    spec,
    RlsOperation.update,
    'member.${id.columnName}',
  );
  // Whoever reads the source links their own rows to targets they read.
  final personalAccess = !personal
      ? ''
      : '''

if not (${_targetReadableByIdExpression(sourceField.reference!, sourceId)}) or exists (
  with $requestedCte
  select 1 from requested
  where not (${_targetReadableByIdExpression(targetField.reference!, 'requested.target_id')})
     or exists (
       select 1 from public.${spec.tableName} other
       where other.${sourceField.columnName} = $sourceId
         and other.${targetField.columnName} = requested.target_id
         and other.${owner.columnName} <> auth.uid()
     )
) then
  raise exception 'Relationship access denied' using errcode = '42501';
end if;''';
  final allowedKeys = [
    "'sourceId', 'baseActiveLinkIds', 'activeMembers'",
    if (personal) "'${owner.name}'",
  ].join(', ');
  final ownerCheck = !personal
      ? ''
      : '''

if (current_operation -> 'patch') ? '${owner.name}'
   and (current_operation -> 'patch' ->> '${owner.name}')::uuid
     is distinct from auth.uid() then
  raise exception 'Relationship access denied' using errcode = '42501';
end if;''';
  final orderScopeSql = !ordered
      ? ''
      : '''
insert into public.local_entity_order_scopes (entity_type, scope_key)
values ('${spec.className}', $sourceId::text)
on conflict (entity_type, scope_key) do nothing;
update public.local_entity_order_scopes scope
set version = scope.version + 1
where scope.entity_type = '${spec.className}'
  and scope.scope_key = $sourceId::text
returning scope.version into current_order_scope_version;''';

  return '''
if exists (
  select 1 from jsonb_object_keys(current_operation -> 'patch') key
  where not (key = any(array[$allowedKeys]::text[]))
) or not ((current_operation -> 'patch') ?&
    array['sourceId', 'baseActiveLinkIds', 'activeMembers']) then
  raise exception 'Relationship replacement has invalid fields'
    using errcode = '22023';
end if;
if jsonb_typeof(current_operation -> 'patch' -> 'sourceId') <> 'string'
   or jsonb_typeof(current_operation -> 'patch' -> 'baseActiveLinkIds') <> 'array'
   or jsonb_typeof(current_operation -> 'patch' -> 'activeMembers') <> 'array'
   or exists (
     select 1 from jsonb_array_elements(
       current_operation -> 'patch' -> 'baseActiveLinkIds'
     ) item where jsonb_typeof(item) <> 'string'
   )
   or exists (
     select 1 from jsonb_array_elements(
       current_operation -> 'patch' -> 'activeMembers'
     ) item
     where jsonb_typeof(item) <> 'object'
        or (select count(*) from jsonb_object_keys(item)) <> 2
        or not (item ?& array['linkId', 'targetId'])
        or jsonb_typeof(item -> 'linkId') <> 'string'
        or jsonb_typeof(item -> 'targetId') <> 'string'
   ) then
  raise exception 'Relationship replacement has invalid field types'
    using errcode = '22023';
end if;
if (select count(distinct value) from jsonb_array_elements_text(
      current_operation -> 'patch' -> 'baseActiveLinkIds')) <>
    jsonb_array_length(current_operation -> 'patch' -> 'baseActiveLinkIds')
   or (select count(distinct member ->> 'linkId') from jsonb_array_elements(
      current_operation -> 'patch' -> 'activeMembers') member) <>
    jsonb_array_length(current_operation -> 'patch' -> 'activeMembers')
   or (select count(distinct member ->> 'targetId') from jsonb_array_elements(
      current_operation -> 'patch' -> 'activeMembers') member) <>
    jsonb_array_length(current_operation -> 'patch' -> 'activeMembers') then
  raise exception 'Relationship replacement identities must be unique'
    using errcode = '22023';
end if;
if not exists (
  select 1 from public.${source.tableName} source
  where source.${source.idField.columnName} = $sourceId
) then
  raise exception 'Relationship source not found' using errcode = 'P0002';
end if;$ownerCheck$personalAccess
perform pg_advisory_xact_lock(
  hashtextextended('${spec.className}:relationship:' || $sourceId::text, 0)
);
perform 1 from public.${spec.tableName} member
where member.${sourceField.columnName} = $sourceId
for update;
if $baseComparison then
  raise exception 'Exact relationship membership changed'
    using errcode = 'PT409';
end if;
if exists (
  with $requestedCte
  select 1 from requested
  where not exists (
    select 1 from public.${target.tableName} target
    where target.${target.idField.columnName} = requested.target_id
  )
) then
  raise exception 'Relationship target not found' using errcode = 'P0002';
end if;
if exists (
  with $requestedCte
  select 1 from requested
  join public.${spec.tableName} member
    on member.${sourceField.columnName} = $sourceId
   and member.${targetField.columnName} = requested.target_id
  where member.${id.columnName} <> requested.link_id
) or exists (
  with $requestedCte
  select 1 from requested
  join public.${spec.tableName} occupied
    on occupied.${id.columnName} = requested.link_id
  where occupied.${sourceField.columnName} <> $sourceId
     or occupied.${targetField.columnName} <> requested.target_id
) then
  raise exception 'Relationship pair identity changed' using errcode = 'PT409';
end if;
if exists (
  select 1 from public.${spec.tableName} member
  where member.${sourceField.columnName} = $sourceId
    and member.${deletedAt.columnName} is null${personal ? '\n    and member.${owner.columnName} = auth.uid()' : ''}
    and not ($existingAuthorization)
) then
  raise exception 'Relationship access denied' using errcode = '42501';
end if;
if exists (
  with $requestedCte
  select 1
  from requested
  cross join public.${source.tableName} source
  where source.${source.idField.columnName} = $sourceId
    and not exists (
      select 1 from public.${spec.tableName} existing
      where existing.${sourceField.columnName} = $sourceId
        and existing.${targetField.columnName} = requested.target_id
    )
    and not ($createAuthorization)
) then
  raise exception 'Relationship create access denied' using errcode = '42501';
end if;
update public.${spec.tableName} member
set ${activeField.columnName} = false,
    ${updatedAt == null ? '' : '${updatedAt.columnName} = now(),\n    '}${version.columnName} = member.${version.columnName} + 1
where member.${sourceField.columnName} = $sourceId
  and member.${activeField.columnName}
  and member.${deletedAt.columnName} is null${personal ? '\n  and member.${owner.columnName} = auth.uid()' : ''}
  and not exists (
    select 1 from jsonb_array_elements(
      current_operation -> 'patch' -> 'activeMembers'
    ) requested
    where (requested ->> 'linkId')::uuid = member.${id.columnName}
  );
with $requestedCte
update public.${spec.tableName} member
set $updateAssignments
from requested
where member.${id.columnName} = requested.link_id
  and member.${sourceField.columnName} = $sourceId
  and member.${targetField.columnName} = requested.target_id
  and member.${deletedAt.columnName} is null;
with $requestedCte
insert into public.${spec.tableName} (${insertColumns.join(', ')})
select ${insertValues.join(', ')}
from requested
cross join public.${source.tableName} source
where source.${source.idField.columnName} = $sourceId
  and not exists (
    select 1 from public.${spec.tableName} existing
    where existing.${id.columnName} = requested.link_id
  );$orderScopeSql
select * into canonical from public.${spec.tableName}
where ${id.columnName} = (current_operation ->> 'entityId')::uuid;
if not found then
  raise exception 'Relationship command anchor not found' using errcode = 'P0002';
end if;''';
}

String _orderedTransferCommandSql(EntitySpec spec) {
  final rank = spec.orderRankField!;
  final targetFields = spec.orderScopeTransferFields;
  final targetNames = targetFields.map((field) => "'${field.name}'").join(', ');
  final typeChecks = targetFields
      .map(_orderTransferJsonTypeCheck)
      .join('\n   or ');
  final sourceKey = _orderScopeRowExpression(spec, 'canonical');
  final lockedSourceKey = _orderScopeRowExpression(spec, 'candidate');
  final targetKey = _orderScopeTransferKeyExpression(spec);
  final targetScope = _orderScopeTransferJsonExpression(spec);
  final targetMemberCheck = _orderScopeRowMatchesTransferTarget(spec, 'member');
  final targetMemberScopeCheck = ' and $targetMemberCheck';
  final targetAssignments = targetFields
      .map(
        (field) =>
            '${field.columnName} = ${_jsonCast("current_operation -> 'patch' -> 'targetScope' -> '${field.name}'", field)}',
      )
      .join(',\n    ');
  final recursiveField = targetFields
      .where((field) => field.reference?.targetClassName == spec.className)
      .firstOrNull;
  final hierarchyPartitionLock = recursiveField == null
      ? ''
      : '''
perform pg_advisory_xact_lock(
  hashtextextended(${_orderHierarchyPartitionLockExpression(spec)}, 0)
);''';
  final cycleValidation = recursiveField == null
      ? ''
      : '''
if current_operation -> 'patch' -> 'targetScope' -> '${recursiveField.name}' <> 'null'::jsonb
   and exists (
     with recursive ancestors(entity_id, parent_id) as (
       select candidate.${spec.idField.columnName}, candidate.${recursiveField.columnName}
       from public.${spec.tableName} candidate
       where candidate.${spec.idField.columnName} =
         (current_operation -> 'patch' -> 'targetScope' ->> '${recursiveField.name}')::uuid
       union
       select parent.${spec.idField.columnName}, parent.${recursiveField.columnName}
       from public.${spec.tableName} parent
       join ancestors child
         on parent.${spec.idField.columnName} = child.parent_id
     )
     select 1 from ancestors
     where entity_id = (current_operation ->> 'entityId')::uuid
   ) then
  raise exception 'Ordered hierarchy transfer would create a cycle'
    using errcode = '23514';
end if;''';
  final referenceValidation = _referenceValidation(
    spec,
    "current_operation -> 'patch' -> 'targetScope'",
    rowOwnerExpression: _currentRowOwnerExpression(
      spec,
      "(current_operation ->> 'entityId')::uuid",
    ),
    movedIdExpression: "(current_operation ->> 'entityId')::uuid",
    indent: '',
  );
  final maximum = GeneratedOrderRanks.upperBoundaryValue;
  final indexedRecovery = _orderedIndexedWindowRecoverySql(
    spec,
    placementExpression: "current_operation -> 'patch' ->> 'placement'",
    memberScopeCheck: targetMemberScopeCheck,
    excludeEntity: true,
    supportsAnchor: false,
    maximum: maximum,
  );
  final boundedRecovery =
      '''with ordered_scope as (
    select
      member.${spec.idField.columnName} as member_id,
      row_number() over (
        order by member.${rank.columnName}, member.${spec.idField.columnName}
      ) as position,
      count(*) over () as scope_size
    from public.${spec.tableName} member
    where ${_orderMembershipSql(spec, 'member')}
      and $targetMemberCheck
  ), rebalanced as (
    select
      member_id,
      trunc(($maximum::numeric * position::numeric) /
        (scope_size::numeric + 1)) as next_rank
    from ordered_scope
  )
  update public.${spec.tableName} member
  set ${rank.columnName} = lpad(rebalanced.next_rank::text, 78, '0'),
      ${spec.serverVersionField.columnName} = member.${spec.serverVersionField.columnName} + 1
  from rebalanced
  where member.${spec.idField.columnName} = rebalanced.member_id;
  if current_operation -> 'patch' ->> 'placement' = 'first' then
    lower_order_rank := 0;
    select member.${rank.columnName}::numeric into upper_order_rank
    from public.${spec.tableName} member
    where ${_orderMembershipSql(spec, 'member')}
      and $targetMemberCheck
    order by member.${rank.columnName}, member.${spec.idField.columnName}
    limit 1;
  else
    upper_order_rank := $maximum::numeric;
    select member.${rank.columnName}::numeric into lower_order_rank
    from public.${spec.tableName} member
    where ${_orderMembershipSql(spec, 'member')}
      and $targetMemberCheck
    order by member.${rank.columnName} desc, member.${spec.idField.columnName} desc
    limit 1;
  end if;
  next_order_rank := trunc((lower_order_rank + upper_order_rank) / 2);
  if next_order_rank <= lower_order_rank or next_order_rank >= upper_order_rank then
    raise exception 'Ordered target scope rank rebalance failed'
      using errcode = 'P0001';
  end if;''';
  final recovery = spec.cardinality == Cardinality.unbounded
      ? indexedRecovery
      : boundedRecovery;
  return '''
if exists (
  select 1 from jsonb_object_keys(current_operation -> 'patch') key
  where not (key = any(array['targetScope', 'placement', 'sourceScopeBaseVersion', 'targetScopeBaseVersion']::text[]))
) or not ((current_operation -> 'patch') ?&
    array['targetScope', 'placement', 'sourceScopeBaseVersion', 'targetScopeBaseVersion']) then
  raise exception 'Ordered transfer has invalid fields' using errcode = '22023';
end if;
if jsonb_typeof(current_operation -> 'patch' -> 'targetScope') <> 'object'
   or jsonb_typeof(current_operation -> 'patch' -> 'placement') <> 'string'
   or current_operation -> 'patch' ->> 'placement' not in ('first', 'last')
   or jsonb_typeof(current_operation -> 'patch' -> 'sourceScopeBaseVersion') <> 'number'
   or (current_operation -> 'patch' ->> 'sourceScopeBaseVersion')::bigint < 0
   or jsonb_typeof(current_operation -> 'patch' -> 'targetScopeBaseVersion') <> 'number'
   or (current_operation -> 'patch' ->> 'targetScopeBaseVersion')::bigint < 0
   or $typeChecks then
  raise exception 'Ordered transfer has invalid field types' using errcode = '22023';
end if;
if exists (
  select 1
  from jsonb_object_keys(current_operation -> 'patch' -> 'targetScope') key
  where not (key = any(array[$targetNames]::text[]))
) or not ((current_operation -> 'patch' -> 'targetScope') ?&
    array[$targetNames]) then
  raise exception 'Ordered transfer target scope is incomplete' using errcode = '22023';
end if;
if not (${_rpcAuthorizationExpression(spec, RlsOperation.update, "(current_operation ->> 'entityId')::uuid")}) then
  raise exception 'Entity access denied' using errcode = '42501';
end if;
select * into canonical
from public.${spec.tableName}
where ${spec.idField.columnName} = (current_operation ->> 'entityId')::uuid
  and ${_orderMembershipSql(spec)};
if not found then
  raise exception 'Ordered entity not found' using errcode = 'P0002';
end if;
source_order_scope_key := $sourceKey;
target_order_scope_key := $targetKey;
if source_order_scope_key = target_order_scope_key then
  raise exception 'Ordered transfer must change scope' using errcode = '22023';
end if;
$hierarchyPartitionLock
perform pg_advisory_xact_lock(
  hashtextextended('${spec.className}:' || least(source_order_scope_key, target_order_scope_key), 0)
);
perform pg_advisory_xact_lock(
  hashtextextended('${spec.className}:' || greatest(source_order_scope_key, target_order_scope_key), 0)
);
select candidate.* into canonical
from public.${spec.tableName} candidate
where candidate.${spec.idField.columnName} = (current_operation ->> 'entityId')::uuid
  and ${_orderMembershipSql(spec, 'candidate')}
  and $lockedSourceKey = source_order_scope_key
for update;
if not found then
  raise exception 'Ordered entity left its source scope' using errcode = 'PT409';
end if;
$referenceValidation$cycleValidation
source_order_scope := ${_orderScopeRowJsonExpression(spec, 'canonical')};
target_order_scope := $targetScope;
insert into public.local_entity_order_scopes (entity_type, scope_key)
values
  ('${spec.className}', source_order_scope_key),
  ('${spec.className}', target_order_scope_key)
on conflict (entity_type, scope_key) do nothing;
select scope.version into source_order_scope_version
from public.local_entity_order_scopes scope
where scope.entity_type = '${spec.className}'
  and scope.scope_key = source_order_scope_key
for update;
select scope.version into target_order_scope_version
from public.local_entity_order_scopes scope
where scope.entity_type = '${spec.className}'
  and scope.scope_key = target_order_scope_key
for update;
if (current_operation -> 'patch' ->> 'sourceScopeBaseVersion')::bigint
      > source_order_scope_version
   or (current_operation -> 'patch' ->> 'targetScopeBaseVersion')::bigint
      > target_order_scope_version then
  raise exception 'Ordered scope base version is ahead of the server'
    using errcode = '22023';
end if;
if current_operation -> 'patch' ->> 'placement' = 'first' then
  lower_order_rank := 0;
  select member.${rank.columnName}::numeric into upper_order_rank
  from public.${spec.tableName} member
  where ${_orderMembershipSql(spec, 'member')}
    and $targetMemberCheck
  order by member.${rank.columnName}, member.${spec.idField.columnName}
  limit 1;
  if not found then upper_order_rank := $maximum::numeric; end if;
else
  upper_order_rank := $maximum::numeric;
  select member.${rank.columnName}::numeric into lower_order_rank
  from public.${spec.tableName} member
  where ${_orderMembershipSql(spec, 'member')}
    and $targetMemberCheck
  order by member.${rank.columnName} desc, member.${spec.idField.columnName} desc
  limit 1;
  if not found then lower_order_rank := 0; end if;
end if;
next_order_rank := trunc((lower_order_rank + upper_order_rank) / 2);
if next_order_rank <= lower_order_rank or next_order_rank >= upper_order_rank then
$recovery
end if;
update public.${spec.tableName}
set $targetAssignments,
    ${rank.columnName} = lpad(next_order_rank::text, 78, '0'),
    ${spec.serverVersionField.columnName} = canonical.${spec.serverVersionField.columnName} + 1
where ${spec.idField.columnName} = canonical.${spec.idField.columnName}
returning * into canonical;
update public.local_entity_order_scopes scope
set version = scope.version + 1
where scope.entity_type = '${spec.className}'
  and scope.scope_key = source_order_scope_key
returning scope.version into source_order_scope_version;
update public.local_entity_order_scopes scope
set version = scope.version + 1
where scope.entity_type = '${spec.className}'
  and scope.scope_key = target_order_scope_key
returning scope.version into target_order_scope_version;
order_scope_versions := jsonb_build_array(
  jsonb_build_object('scope', source_order_scope, 'version', source_order_scope_version),
  jsonb_build_object('scope', target_order_scope, 'version', target_order_scope_version)
);
current_order_scope_version := null;''';
}

String _orderedReorderCommandSql(EntitySpec spec) {
  final rank = spec.orderRankField!;
  final scopeLookupExpression = _orderScopeRowExpression(spec, null);
  final lockedScopeExpression = _orderScopeRowExpression(spec, 'candidate');
  final memberScopeCheck = spec.hasRootOrderScope
      ? ''
      : ' and ${_orderScopeRowsMatch(spec, left: 'member', right: 'canonical')}';
  final memberAuthorization = _rpcAuthorizationExpression(
    spec,
    RlsOperation.update,
    'requested.member_id',
  );
  final maximum = GeneratedOrderRanks.upperBoundaryValue;
  return '''
if exists (
  select 1 from jsonb_object_keys(current_operation -> 'patch') key
  where not (key = any(array['orderedIds', 'scopeBaseVersion']::text[]))
) or not ((current_operation -> 'patch') ?&
    array['orderedIds', 'scopeBaseVersion']) then
  raise exception 'Exact reorder has invalid fields' using errcode = '22023';
end if;
if jsonb_typeof(current_operation -> 'patch' -> 'orderedIds') <> 'array'
   or jsonb_array_length(current_operation -> 'patch' -> 'orderedIds') = 0
   or jsonb_typeof(current_operation -> 'patch' -> 'scopeBaseVersion') <> 'number'
   or (current_operation -> 'patch' ->> 'scopeBaseVersion')::bigint < 0
   or exists (
     select 1
     from jsonb_array_elements(current_operation -> 'patch' -> 'orderedIds') item
     where jsonb_typeof(item) <> 'string'
   ) then
  raise exception 'Exact reorder has invalid field types' using errcode = '22023';
end if;
if (
  select count(distinct value)
  from jsonb_array_elements_text(current_operation -> 'patch' -> 'orderedIds')
) <> jsonb_array_length(current_operation -> 'patch' -> 'orderedIds') then
  raise exception 'Exact reorder identities must be unique' using errcode = '22023';
end if;
select $scopeLookupExpression into order_scope_key
from public.${spec.tableName}
where ${spec.idField.columnName} = (current_operation ->> 'entityId')::uuid
  and ${_orderMembershipSql(spec)};
if not found then
  raise exception 'Ordered entity not found' using errcode = 'P0002';
end if;
perform pg_advisory_xact_lock(
  hashtextextended('${spec.className}:' || order_scope_key, 0)
);
select candidate.* into canonical from public.${spec.tableName} candidate
where candidate.${spec.idField.columnName} = (current_operation ->> 'entityId')::uuid
  and ${_orderMembershipSql(spec, 'candidate')}
  and $lockedScopeExpression = order_scope_key
for update;
if not found then
  raise exception 'Ordered entity left its canonical scope' using errcode = 'PT409';
end if;
insert into public.local_entity_order_scopes (entity_type, scope_key)
values ('${spec.className}', order_scope_key)
on conflict (entity_type, scope_key) do nothing;
select scope.version into current_order_scope_version
from public.local_entity_order_scopes scope
where scope.entity_type = '${spec.className}'
  and scope.scope_key = order_scope_key
for update;
if (current_operation -> 'patch' ->> 'scopeBaseVersion')::bigint
    > current_order_scope_version then
  raise exception 'Ordered scope base version is ahead of the server'
    using errcode = '22023';
end if;
if exists (
  with requested as (
    select value::uuid as member_id
    from jsonb_array_elements_text(
      current_operation -> 'patch' -> 'orderedIds'
    )
  ), active_members as (
    select member.${spec.idField.columnName} as member_id
    from public.${spec.tableName} member
    where ${_orderMembershipSql(spec, 'member')}$memberScopeCheck
  )
  select 1
  from requested
  full outer join active_members using (member_id)
  where requested.member_id is null or active_members.member_id is null
) then
  raise exception 'Exact ordered membership changed' using errcode = 'PT409';
end if;
if exists (
  select 1
  from (
    select value::uuid as member_id
    from jsonb_array_elements_text(
      current_operation -> 'patch' -> 'orderedIds'
    )
  ) requested
  where not ($memberAuthorization)
) then
  raise exception 'Entity access denied' using errcode = '42501';
end if;
with requested as (
  select
    value::uuid as member_id,
    ordinality::numeric as position,
    jsonb_array_length(
      current_operation -> 'patch' -> 'orderedIds'
    )::numeric as scope_size
  from jsonb_array_elements_text(
    current_operation -> 'patch' -> 'orderedIds'
  ) with ordinality
)
update public.${spec.tableName} member
set ${rank.columnName} = lpad(
      trunc(($maximum::numeric * requested.position) /
        (requested.scope_size + 1))::text,
      78,
      '0'
    ),
    ${spec.serverVersionField.columnName} =
      member.${spec.serverVersionField.columnName} + 1
from requested
where member.${spec.idField.columnName} = requested.member_id;
select * into canonical from public.${spec.tableName}
where ${spec.idField.columnName} = (current_operation ->> 'entityId')::uuid;
update public.local_entity_order_scopes scope
set version = scope.version + 1
where scope.entity_type = '${spec.className}'
  and scope.scope_key = order_scope_key
returning scope.version into current_order_scope_version;''';
}

String _orderedMoveCommandSql(EntitySpec spec) {
  final rank = spec.orderRankField!;
  final scopeLookupExpression = _orderScopeRowExpression(spec, null);
  final lockedScopeExpression = _orderScopeRowExpression(spec, 'candidate');
  final neighborScopeCheck = spec.hasRootOrderScope
      ? ''
      : ' and ${_orderScopeRowsMatch(spec, left: 'neighbor', right: 'canonical')}';
  final memberScopeCheck = spec.hasRootOrderScope
      ? ''
      : ' and ${_orderScopeRowsMatch(spec, left: 'member', right: 'canonical')}';
  final maximum = GeneratedOrderRanks.upperBoundaryValue;
  final resolveBounds = _orderedMoveBoundsSql(
    spec,
    rank: rank,
    neighborScopeCheck: neighborScopeCheck,
    maximum: maximum,
  );
  final indexedRecovery = _orderedIndexedWindowRecoverySql(
    spec,
    placementExpression: "current_operation -> 'patch' ->> 'placement'",
    memberScopeCheck: memberScopeCheck,
    excludeEntity: true,
    supportsAnchor: true,
    maximum: maximum,
  );
  final boundedRecovery =
      '''with ordered_scope as (
    select
      member.${spec.idField.columnName} as member_id,
      row_number() over (
        order by member.${rank.columnName}, member.${spec.idField.columnName}
      ) as position,
      count(*) over () as scope_size
    from public.${spec.tableName} member
    where ${_orderMembershipSql(spec, 'member')}$memberScopeCheck
  ), rebalanced as (
    select
      member_id,
      trunc(
        ($maximum::numeric * position::numeric) /
        (scope_size::numeric + 1)
      ) as next_rank
    from ordered_scope
  )
  update public.${spec.tableName} member
  set ${rank.columnName} = lpad(rebalanced.next_rank::text, 78, '0'),
      ${spec.serverVersionField.columnName} =
        member.${spec.serverVersionField.columnName} + 1
  from rebalanced
  where member.${spec.idField.columnName} = rebalanced.member_id;
  $resolveBounds
  next_order_rank := trunc((lower_order_rank + upper_order_rank) / 2);
  if next_order_rank <= lower_order_rank
     or next_order_rank >= upper_order_rank then
    raise exception 'Ordered scope rank rebalance failed' using errcode = 'P0001';
  end if;''';
  final recovery = spec.cardinality == Cardinality.unbounded
      ? indexedRecovery
      : boundedRecovery;
  return '''
if exists (
  select 1 from jsonb_object_keys(current_operation -> 'patch') key
  where not (key = any(array['placement', 'anchorId', 'scopeBaseVersion']::text[]))
) or not ((current_operation -> 'patch') ?&
    array['placement', 'anchorId', 'scopeBaseVersion']) then
  raise exception 'Ordered move has invalid fields' using errcode = '22023';
end if;
if jsonb_typeof(current_operation -> 'patch' -> 'scopeBaseVersion') <> 'number'
   or (current_operation -> 'patch' ->> 'scopeBaseVersion')::bigint < 0
   or jsonb_typeof(current_operation -> 'patch' -> 'placement') <> 'string'
   or jsonb_typeof(current_operation -> 'patch' -> 'anchorId')
        not in ('string', 'null') then
  raise exception 'Ordered move has invalid field types' using errcode = '22023';
end if;
if current_operation -> 'patch' ->> 'placement'
      not in ('before', 'after', 'first', 'last')
   or ((current_operation -> 'patch' ->> 'placement') in ('before', 'after'))
      <> (current_operation -> 'patch' -> 'anchorId' <> 'null'::jsonb) then
  raise exception 'Ordered move has invalid placement and anchor'
    using errcode = '22023';
end if;
if not (${_rpcAuthorizationExpression(spec, RlsOperation.update, "(current_operation ->> 'entityId')::uuid")}) then
  raise exception 'Entity access denied' using errcode = '42501';
end if;
select $scopeLookupExpression into order_scope_key
from public.${spec.tableName}
where ${spec.idField.columnName} = (current_operation ->> 'entityId')::uuid
  and ${_orderMembershipSql(spec)};
if not found then
  raise exception 'Ordered entity not found' using errcode = 'P0002';
end if;
perform pg_advisory_xact_lock(
  hashtextextended('${spec.className}:' || order_scope_key, 0)
);
select candidate.* into canonical from public.${spec.tableName} candidate
where candidate.${spec.idField.columnName} = (current_operation ->> 'entityId')::uuid
  and ${_orderMembershipSql(spec, 'candidate')}
  and $lockedScopeExpression = order_scope_key
for update;
if not found then
  raise exception 'Ordered entity left its canonical scope' using errcode = 'PT409';
end if;
insert into public.local_entity_order_scopes (entity_type, scope_key)
values ('${spec.className}', order_scope_key)
on conflict (entity_type, scope_key) do nothing;
select scope.version into current_order_scope_version
from public.local_entity_order_scopes scope
where scope.entity_type = '${spec.className}'
  and scope.scope_key = order_scope_key
for update;
if (current_operation -> 'patch' ->> 'scopeBaseVersion')::bigint
    > current_order_scope_version then
  raise exception 'Ordered scope base version is ahead of the server'
    using errcode = '22023';
end if;
if current_operation -> 'patch' -> 'anchorId' <> 'null'::jsonb
   and current_operation ->> 'entityId' =
       current_operation -> 'patch' ->> 'anchorId' then
  raise exception 'Ordered entity cannot be its own anchor' using errcode = '22023';
end if;
$resolveBounds
next_order_rank := trunc((lower_order_rank + upper_order_rank) / 2);
if next_order_rank <= lower_order_rank or next_order_rank >= upper_order_rank then
$recovery
end if;
update public.${spec.tableName}
set ${rank.columnName} = lpad(next_order_rank::text, 78, '0'),
    ${spec.serverVersionField.columnName} =
      ${spec.serverVersionField.columnName} + 1
where ${spec.idField.columnName} = canonical.${spec.idField.columnName}
returning * into canonical;
update public.local_entity_order_scopes scope
set version = scope.version + 1
where scope.entity_type = '${spec.className}'
  and scope.scope_key = order_scope_key
returning scope.version into current_order_scope_version;''';
}

String _orderedMoveBoundsSql(
  EntitySpec spec, {
  required FieldSpec rank,
  required String neighborScopeCheck,
  required String maximum,
}) =>
    '''
if current_operation -> 'patch' ->> 'placement' = 'first' then
  lower_order_rank := 0;
  select neighbor.${rank.columnName}::numeric into upper_order_rank
  from public.${spec.tableName} neighbor
  where ${_orderMembershipSql(spec, 'neighbor')}
    and neighbor.${spec.idField.columnName} <>
        (current_operation ->> 'entityId')::uuid$neighborScopeCheck
  order by neighbor.${rank.columnName}, neighbor.${spec.idField.columnName}
  limit 1;
  if not found then
    upper_order_rank := $maximum::numeric;
  end if;
elsif current_operation -> 'patch' ->> 'placement' = 'last' then
  upper_order_rank := $maximum::numeric;
  select neighbor.${rank.columnName}::numeric into lower_order_rank
  from public.${spec.tableName} neighbor
  where ${_orderMembershipSql(spec, 'neighbor')}
    and neighbor.${spec.idField.columnName} <>
        (current_operation ->> 'entityId')::uuid$neighborScopeCheck
  order by neighbor.${rank.columnName} desc,
           neighbor.${spec.idField.columnName} desc
  limit 1;
  if not found then
    lower_order_rank := 0;
  end if;
else
  select neighbor.${rank.columnName}::numeric into anchor_order_rank
  from public.${spec.tableName} neighbor
  where neighbor.${spec.idField.columnName} =
      (current_operation -> 'patch' ->> 'anchorId')::uuid
    and ${_orderMembershipSql(spec, 'neighbor')}$neighborScopeCheck;
  if not found then
    raise exception 'Ordered anchor is outside the canonical scope'
      using errcode = '22023';
  end if;
  if current_operation -> 'patch' ->> 'placement' = 'before' then
    upper_order_rank := anchor_order_rank;
    select neighbor.${rank.columnName}::numeric into lower_order_rank
    from public.${spec.tableName} neighbor
    where ${_orderMembershipSql(spec, 'neighbor')}
      and neighbor.${spec.idField.columnName} <>
          (current_operation ->> 'entityId')::uuid$neighborScopeCheck
      and (neighbor.${rank.columnName},
           neighbor.${spec.idField.columnName}) <
          (lpad(anchor_order_rank::text, 78, '0'),
           (current_operation -> 'patch' ->> 'anchorId')::uuid)
    order by neighbor.${rank.columnName} desc,
             neighbor.${spec.idField.columnName} desc
    limit 1;
    if not found then
      lower_order_rank := 0;
    end if;
  else
    lower_order_rank := anchor_order_rank;
    select neighbor.${rank.columnName}::numeric into upper_order_rank
    from public.${spec.tableName} neighbor
    where ${_orderMembershipSql(spec, 'neighbor')}
      and neighbor.${spec.idField.columnName} <>
          (current_operation ->> 'entityId')::uuid$neighborScopeCheck
      and (neighbor.${rank.columnName},
           neighbor.${spec.idField.columnName}) >
          (lpad(anchor_order_rank::text, 78, '0'),
           (current_operation -> 'patch' ->> 'anchorId')::uuid)
    order by neighbor.${rank.columnName}, neighbor.${spec.idField.columnName}
    limit 1;
    if not found then
      upper_order_rank := $maximum::numeric;
    end if;
  end if;
end if;''';

String _indentSql(String source, int spaces) {
  final prefix = ' ' * spaces;
  return source
      .split('\n')
      .map((line) => line.isEmpty ? '' : '$prefix$line')
      .join('\n');
}

void _emitSyncInfrastructure(
  StringBuffer buffer,
  EntitySpec spec, {
  required bool includeSharedTables,
  required bool includeOrderScopeTable,
}) {
  final ownerColumn = spec.ownerField.columnName;
  if (includeSharedTables) {
    buffer
      ..writeln()
      ..writeln(
        'create table if not exists public.local_entity_operation_receipts (',
      )
      ..writeln('  operation_id uuid not null,')
      ..writeln('  user_id uuid not null,')
      ..writeln('  entity_type text not null,')
      ..writeln('  entity_id uuid not null,')
      ..writeln('  result jsonb not null,')
      ..writeln('  accepted_at timestamptz not null default now(),')
      // Operation ids are client-chosen, so each account owns its own id
      // space: another account reusing an id never collides with this one.
      ..writeln('  primary key (user_id, operation_id)')
      ..writeln(');')
      ..writeln(
        'alter table public.local_entity_operation_receipts enable row level security;',
      )
      ..writeln(
        'drop policy if exists local_entity_receipts_owner on '
        'public.local_entity_operation_receipts;',
      )
      ..writeln(
        'create policy local_entity_receipts_owner on '
        'public.local_entity_operation_receipts for all to authenticated '
        'using ((select auth.uid()) = user_id) '
        'with check ((select auth.uid()) = user_id);',
      )
      ..writeln(
        'revoke all on public.local_entity_operation_receipts '
        'from anon, authenticated;',
      );
    if (includeOrderScopeTable) {
      buffer
        ..writeln()
        ..writeln(
          'create table if not exists public.local_entity_order_scopes (',
        )
        ..writeln('  entity_type text not null,')
        ..writeln('  scope_key text not null,')
        ..writeln('  version bigint not null default 0 check (version >= 0),')
        ..writeln('  primary key (entity_type, scope_key)')
        ..writeln(');')
        ..writeln(
          'alter table public.local_entity_order_scopes enable row level security;',
        )
        ..writeln(
          'revoke all on public.local_entity_order_scopes '
          'from anon, authenticated;',
        );
    }
    buffer
      ..writeln()
      ..writeln('create table if not exists public.local_entity_changes (')
      ..writeln('  sequence bigint generated always as identity primary key,')
      ..writeln('  entity_type text not null,')
      ..writeln('  entity_id uuid not null,')
      ..writeln('  owner_id uuid not null,')
      ..writeln('  server_version bigint not null,')
      ..writeln('  operation_id uuid,')
      // The account whose request wrote the change. Operation ids are only
      // unique per account, and the entity owner is not the author of a
      // collaborator's change.
      ..writeln('  written_by uuid default auth.uid(),')
      ..writeln('  audience_user_id uuid,')
      ..writeln('  is_revocation boolean not null default false,')
      ..writeln('  record jsonb not null,')
      ..writeln('  changed_at timestamptz not null default now()')
      ..writeln(');')
      ..writeln(
        'create index if not exists local_entity_changes_type_sequence_idx on '
        'public.local_entity_changes (entity_type, sequence);',
      )
      ..writeln(
        'create index if not exists local_entity_changes_identity_idx on '
        'public.local_entity_changes '
        '(entity_type, entity_id, audience_user_id, sequence);',
      )
      // Every push finds the change its account's operation captured.
      ..writeln(
        'create index if not exists local_entity_changes_operation_idx on '
        'public.local_entity_changes (operation_id, written_by, sequence) '
        'where operation_id is not null;',
      )
      // Principal retirement purges the changes of one owner or audience.
      ..writeln(
        'create index if not exists local_entity_changes_owner_idx on '
        'public.local_entity_changes (owner_id);',
      )
      ..writeln(
        'create index if not exists local_entity_changes_audience_idx on '
        'public.local_entity_changes (audience_user_id) '
        'where audience_user_id is not null;',
      )
      ..writeln(
        'alter table public.local_entity_changes enable row level security;',
      )
      ..writeln(
        'revoke all on public.local_entity_changes from anon, authenticated;',
      )
      ..writeln()
      // Who may pull each change is decided once, when it is recorded, so a
      // pull reads only the rows addressed to its caller instead of judging
      // every account's history. A change superseded by a later one takes its
      // addressing with it.
      ..writeln(
        'create table if not exists public.local_entity_change_recipients (',
      )
      ..writeln(
        '  user_id uuid not null references auth.users (id) on delete cascade,',
      )
      ..writeln(
        '  sequence bigint not null references public.local_entity_changes '
        '(sequence) on delete cascade on update cascade,',
      )
      ..writeln('  primary key (user_id, sequence)')
      ..writeln(');')
      ..writeln(
        'create index if not exists local_entity_change_recipients_sequence_idx '
        'on public.local_entity_change_recipients (sequence);',
      )
      ..writeln(
        'alter table public.local_entity_change_recipients '
        'enable row level security;',
      )
      ..writeln(
        'revoke all on public.local_entity_change_recipients '
        'from anon, authenticated;',
      )
      ..writeln()
      ..write(_changeSequencingSql)
      ..writeln()
      ..write(_changeSignalSql)
      ..writeln()
      ..write(_changeSupersessionSql);
  }
  buffer
    ..writeln()
    ..writeln(
      'create or replace function public.capture_${spec.tableName}_change()',
    )
    ..writeln('returns trigger')
    ..writeln('language plpgsql')
    ..writeln('security definer')
    ..writeln("set search_path = ''")
    ..writeln('as \$\$')
    ..writeln('begin')
    ..writeln(
      "  delete from public.local_entity_changes where entity_type = "
      "'${spec.className}' and entity_id = new.${spec.idField.columnName} "
      'and audience_user_id is null;',
    )
    ..writeln(
      '  insert into public.local_entity_changes '
      '(entity_type, entity_id, owner_id, server_version, operation_id, '
      'audience_user_id, is_revocation, record)',
    )
    ..writeln(
      "  values ('${spec.className}', new.${spec.idField.columnName}, "
      'new.$ownerColumn, new.${spec.serverVersionField.columnName}, '
      "nullif(current_setting('app.operation_id', true), '')::uuid, "
      'null, false, to_jsonb(new));',
    )
    ..writeln('  return new;')
    ..writeln('end;')
    ..writeln('\$\$;')
    ..writeln(
      'revoke all on function public.capture_${spec.tableName}_change() '
      'from $supabaseApiRoles;',
    )
    ..writeln(
      'drop trigger if exists ${spec.tableName}_capture_change '
      'on public.${spec.tableName};',
    )
    ..writeln(
      'create trigger ${spec.tableName}_capture_change after insert or update '
      'on public.${spec.tableName} for each row execute function '
      'public.capture_${spec.tableName}_change();',
    );
}

/// Refuses the batch while [guard] withholds the entity type from the
/// caller, with [pushPausedSqlState] so the client keeps the work queued.
String _pushGuardSql(String guard, EntitySpec spec) =>
    "  if not $guard('${spec.className}') then\n"
    "    raise exception 'Sync is paused for this account' "
    "using errcode = '$pushPausedSqlState';\n"
    '  end if;\n';

void _emitEntityFunctions(
  StringBuffer buffer,
  EntitySpec spec, {
  EntitySpec? activitySource,
  ActiveRelationshipCollectionSpec? activeRelationship,
  required bool includePull,
  String? pushGuard,
}) {
  final supportsRelationshipReplace =
      activeRelationship?.cardinality == Cardinality.bounded;
  final hasMultiRowCommand =
      spec.hasOrderedCapability || supportsRelationshipReplace;
  final mutable = spec.fields.where(
    (field) => !field.isId && spec.isPatchable(field),
  );
  final commandFields = spec.commands
      .map(
        (command) => spec.fields.singleWhere(
          (field) => field.name == command.targetField,
        ),
      )
      .toSet();
  final assignments = <FieldSpec>{...mutable, ...commandFields}
      .map((field) {
        final operation = spec.isCommandOnly(field) ? 'delete' : 'patch';
        return '    ${field.columnName} = case when p_operation = \'$operation\' '
            'and p_patch ? \'${field.name}\' '
            'then ${_jsonCast("p_patch -> '${field.name}'", field)} '
            'else current_row.${field.columnName} end';
      })
      .join(',\n');
  final createFields = spec.fields
      .where((field) => field.inCreatePayload && !spec.isCommandOnly(field))
      .toList(growable: false);
  final createColumns = createFields
      .map((field) => field.columnName)
      .join(', ');
  final createValues = createFields
      .map(
        (field) =>
            _jsonCast("current_operation -> 'patch' -> '${field.name}'", field),
      )
      .join(', ');
  final createFieldNames = createFields
      .map((field) => "'${field.name}'")
      .join(', ');
  final createRequiredFieldNames = createFields
      .where(
        (field) => !spec.hasOrderedCapability || field != spec.orderRankField,
      )
      .map((field) => "'${field.name}'")
      .join(', ');
  final stateOperations = [
    if (spec.canUpdate) 'patch',
    if (spec.canDelete) 'delete',
  ];
  final supportedOperations = [
    if (spec.canCreate) 'create',
    ...stateOperations,
    if (spec.canCommand || supportsRelationshipReplace) 'command',
  ];
  final stateOperationSql = stateOperations.map((name) => "'$name'").join(', ');
  final supportedOperationSql = supportedOperations
      .map((name) => "'$name'")
      .join(', ');
  final updateAuthorizationSql = spec.canUpdate
      ? """
  if p_operation = 'patch' and not (${_rpcAuthorizationExpression(spec, RlsOperation.update, 'p_id')}) then
    raise exception 'Entity access denied' using errcode = '42501';
  end if;"""
      : '';
  final deleteAuthorizationSql = spec.canDelete
      ? """
  if p_operation = 'delete' and not (${_rpcAuthorizationExpression(spec, RlsOperation.delete, 'p_id')}) then
    raise exception 'Entity access denied' using errcode = '42501';
  end if;"""
      : '';

  if (supportedOperations.isNotEmpty) {
    _emitProtocolUpcaster(buffer, spec);

    if (spec.hasStateMutations) {
      buffer
        ..writeln()
        ..writeln(
          'create or replace function public.apply_${spec.tableName}_patch(',
        )
        ..writeln('  p_id uuid,')
        ..writeln('  p_base_server_version bigint,')
        ..writeln('  p_operation text,')
        ..writeln('  p_patch jsonb')
        ..writeln(') returns public.${spec.tableName}')
        ..writeln('language plpgsql')
        ..writeln('security definer')
        ..writeln("set search_path = ''")
        ..writeln('as \$\$')
        ..writeln('declare')
        ..writeln('  current_row public.${spec.tableName};')
        ..writeln('  updated_row public.${spec.tableName};')
        ..writeln('begin')
        ..writeln('  if auth.uid() is null then')
        ..writeln(
          "    raise exception 'Authentication required' using errcode = '42501';",
        )
        ..writeln('  end if;')
        ..writeln('  if p_operation not in ($stateOperationSql) then')
        ..writeln(
          "    raise exception 'Unsupported operation' using errcode = '22023';",
        )
        ..writeln('  end if;')
        ..writeln(updateAuthorizationSql)
        ..writeln(deleteAuthorizationSql)
        ..writeln(_patchKeyValidation(spec, mutable, commandFields))
        ..writeln(
          _referenceValidation(
            spec,
            'p_patch',
            rowOwnerExpression: _currentRowOwnerExpression(spec, 'p_id'),
            movedIdExpression: 'p_id',
            indent: '  ',
          ),
        )
        ..writeln(
          '  select * into current_row from public.${spec.tableName} '
          'where ${spec.idField.columnName} = p_id for update;',
        )
        ..writeln('  if not found then')
        ..writeln(
          "    raise exception 'Entity not found' using errcode = 'P0002';",
        )
        ..writeln('  end if;');
      final fieldAuthorization = _fieldUpdateAuthorizationSql(spec);
      if (fieldAuthorization.isNotEmpty) {
        buffer.writeln(fieldAuthorization);
      }
      // A patch made on an older version is judged against the row it was
      // made on: the client rebases it after the conflict, and only then do
      // actions and transitions check it against the current row. A
      // first-write-only time another device set meanwhile yields there
      // instead of refusing the patch.
      buffer
        ..writeln(
          '  if current_row.${spec.serverVersionField.columnName} '
          '<> p_base_server_version then',
        )
        ..writeln(
          "    raise exception 'Version conflict' using errcode = 'PT409';",
        )
        ..writeln('  end if;');
      final actionValidation = _actionValidationSql(spec);
      if (actionValidation.isNotEmpty) {
        buffer.writeln(actionValidation);
      }
      final transitionValidation = _transitionValidationSql(spec);
      if (transitionValidation.isNotEmpty) {
        buffer.writeln(transitionValidation);
      }
      buffer
        ..writeln('  update public.${spec.tableName}')
        ..writeln('  set')
        ..writeln(assignments)
        ..writeln(
          '    , ${spec.serverVersionField.columnName} = '
          'current_row.${spec.serverVersionField.columnName} + 1',
        )
        ..writeln('  where ${spec.idField.columnName} = p_id')
        ..writeln('  returning * into updated_row;')
        ..writeln('  return updated_row;')
        ..writeln('end;')
        ..writeln('\$\$;');
    }

    buffer
      ..writeln()
      ..writeln(
        'create or replace function public.push_${spec.tableName}_operations('
        'p_operations jsonb)',
      )
      ..writeln('returns jsonb')
      ..writeln('language plpgsql')
      ..writeln('security definer')
      ..writeln("set search_path = ''")
      ..writeln('as \$\$')
      ..writeln('declare')
      ..writeln('  current_operation jsonb;')
      ..writeln('  operation_uuid uuid;')
      ..writeln('  receipt_result jsonb;')
      ..writeln('  canonical public.${spec.tableName};')
      ..write(
        spec.hasOrderedCapability
            ? '  lower_order_rank numeric;\n'
                  '  upper_order_rank numeric;\n'
                  '  anchor_order_rank numeric;\n'
                  '  next_order_rank numeric;\n'
                  '  current_order_scope_version bigint;\n'
                  '  order_scope_key text;\n'
                  '  order_scope_membership_changed boolean;\n'
                  '${spec.cardinality == Cardinality.unbounded ? '  rebalance_window_size integer;\n  rebalance_member_ids uuid[];\n  rebalance_member_count integer;\n  rebalance_outside_rank numeric;\n  rebalance_lower_rank numeric;\n  rebalance_upper_rank numeric;\n  rebalance_step numeric;\n  rebalance_has_outside boolean;\n' : ''}'
                  "  order_scope_versions jsonb := '[]'::jsonb;\n"
                  '${spec.orderScopeTransferAction == null ? '' : '  source_order_scope_key text;\n  target_order_scope_key text;\n  source_order_scope_version bigint;\n  target_order_scope_version bigint;\n  source_order_scope jsonb;\n  target_order_scope jsonb;\n'}'
                  '  related_changes jsonb;\n'
            : '',
      )
      ..write(
        !spec.hasOrderedCapability && supportsRelationshipReplace
            ? '  related_changes jsonb;\n'
            : '',
      )
      ..write(spec.convergentCreates ? '  converged boolean;\n' : '')
      ..writeln('  change_sequence bigint;')
      ..writeln("  results jsonb := '[]'::jsonb;")
      ..writeln('begin')
      ..writeln('  if auth.uid() is null then')
      ..writeln(
        "    raise exception 'Authentication required' using errcode = '42501';",
      )
      ..writeln('  end if;')
      ..write(pushGuard == null ? '' : _pushGuardSql(pushGuard, spec))
      ..writeln(
        "  if public.is_agent_request() and not public.agent_writable("
        "'${spec.className}') then",
      )
      ..writeln(
        "    raise exception 'Agents cannot change this entity' "
        "using errcode = '42501';",
      )
      ..writeln('  end if;')
      ..writeln(
        '  if public.is_agent_request() and not '
        'public.agent_session_active() then',
      )
      ..writeln(
        "    raise exception 'Agent access was revoked' "
        "using errcode = '42501';",
      )
      ..writeln('  end if;')
      ..writeln("  if jsonb_typeof(p_operations) <> 'array' then")
      ..writeln(
        "    raise exception 'Operations must be an array' using errcode = '22023';",
      )
      ..writeln('  end if;')
      ..writeln('  if jsonb_array_length(p_operations) > 100 then')
      ..writeln(
        "    raise exception 'At most 100 operations are allowed per batch' "
        "using errcode = '22023';",
      )
      ..writeln('  end if;')
      ..writeln(
        '  for current_operation in select value from '
        'jsonb_array_elements(p_operations) loop',
      )
      ..write(
        spec.hasOrderedCapability
            ? '    current_order_scope_version := null;\n'
                  '    order_scope_membership_changed := false;\n'
                  "    order_scope_versions := '[]'::jsonb;\n"
            : '',
      )
      ..write(spec.convergentCreates ? '    converged := false;\n' : '')
      ..writeln(
        '    current_operation := public.upcast_${spec.tableName}_operation('
        'current_operation);',
      )
      ..writeln(
        "    operation_uuid := (current_operation ->> 'operationId')::uuid;",
      )
      ..writeln(
        "    if current_operation ->> 'entityType' <> '${spec.className}' then",
      )
      ..writeln(
        "      raise exception 'Unexpected entity type' using errcode = '22023';",
      )
      ..writeln('    end if;')
      ..writeln(
        "    if coalesce((current_operation ->> 'protocolVersion')::integer, 0) <> ${spec.protocolVersion} then",
      )
      ..writeln(
        "      raise exception 'Unsupported protocol version' using errcode = '22023';",
      )
      ..writeln('    end if;')
      ..writeln(
        "    if jsonb_typeof(current_operation -> 'patch') <> 'object' then",
      )
      ..writeln(
        "      raise exception 'Patch must be an object' using errcode = '22023';",
      )
      ..writeln('    end if;')
      ..writeln(
        '    select receipt.result into receipt_result from '
        'public.local_entity_operation_receipts receipt '
        'where receipt.operation_id = operation_uuid '
        'and receipt.user_id = auth.uid();',
      )
      ..writeln('    if found then')
      ..writeln(
        '      results := results || jsonb_build_array(receipt_result);',
      )
      ..writeln('      continue;')
      ..writeln('    end if;')
      ..writeln(
        "    perform set_config('app.operation_id', operation_uuid::text, true);",
      )
      ..writeln(
        "    if current_operation ->> 'operation' not in ($supportedOperationSql) then",
      )
      ..writeln(
        "      raise exception 'Unsupported operation' using errcode = '22023';",
      )
      ..writeln('    end if;')
      ..writeln(
        _pushOperationRoutingSql(
          spec,
          activitySource: activitySource,
          activeRelationship: supportsRelationshipReplace
              ? activeRelationship
              : null,
          createColumns: createColumns,
          createValues: createValues,
          createFieldNames: createFieldNames,
          createRequiredFieldNames: createRequiredFieldNames,
        ),
      )
      ..write(
        spec.convergentCreates
            ? '    if converged then\n'
                  '      select changes.sequence into change_sequence from '
                  'public.local_entity_changes changes where '
                  "changes.entity_type = '${spec.className}' and "
                  'changes.entity_id = canonical.${spec.idField.columnName} and '
                  '(changes.audience_user_id is null or '
                  'changes.audience_user_id = auth.uid()) '
                  'order by changes.sequence desc limit 1;\n'
                  '    else\n  '
            : '',
      )
      ..writeln(
        '    select changes.sequence into change_sequence from '
        'public.local_entity_changes changes where '
        'changes.operation_id = operation_uuid and '
        'changes.written_by = auth.uid()${hasMultiRowCommand ? " and changes.entity_type = '${spec.className}' and changes.entity_id = canonical.${spec.idField.columnName}" : ''} '
        'order by changes.sequence desc '
        'limit 1;',
      )
      ..write(spec.convergentCreates ? '    end if;\n' : '')
      ..writeln('    if change_sequence is null then')
      ..writeln(
        "      raise exception 'Accepted operation has no change-log entry' "
        "using errcode = 'P0001';",
      )
      ..writeln('    end if;')
      ..write(
        hasMultiRowCommand
            ? "    select coalesce(jsonb_agg(jsonb_build_object("
                  "'entityType', changes.entity_type, "
                  "'record', changes.record, "
                  "'sequence', changes.sequence, "
                  "'operationId', changes.operation_id, "
                  "'serverVersion', changes.server_version) "
                  "order by changes.sequence), '[]'::jsonb) "
                  'into related_changes '
                  'from public.local_entity_changes changes '
                  'where changes.operation_id = operation_uuid '
                  'and changes.written_by = auth.uid() '
                  'and changes.audience_user_id is null '
                  'and not changes.is_revocation '
                  "and not (changes.entity_type = '${spec.className}' "
                  'and changes.entity_id = canonical.${spec.idField.columnName});\n'
            : '',
      )
      ..write(
        spec.hasOrderedCapability
            ? '    if current_order_scope_version is not null then\n'
                  '      order_scope_versions := jsonb_build_array(\n'
                  "        jsonb_build_object('scope', "
                  '${_orderScopeRowJsonExpression(spec, 'canonical')}, '
                  "'version', current_order_scope_version)\n"
                  '      );\n'
                  '    end if;\n'
            : '',
      )
      ..writeln(
        hasMultiRowCommand
            ? "    receipt_result := jsonb_build_object("
                  "'record', to_jsonb(canonical), 'sequence', change_sequence, "
                  "'operationId', operation_uuid, "
                  "'${EntityConventions.serverVersionFieldName}', "
                  'canonical.${spec.serverVersionField.columnName}, '
                  "${spec.hasOrderedCapability ? "'scopeVersions', order_scope_versions, " : ''}"
                  "'relatedChanges', related_changes);"
            : "    receipt_result := jsonb_build_object("
                  "'record', to_jsonb(canonical), 'sequence', change_sequence, "
                  "'operationId', operation_uuid, "
                  "'${EntityConventions.serverVersionFieldName}', "
                  'canonical.${spec.serverVersionField.columnName});',
      )
      ..write(
        spec.convergentCreates
            ? '    if converged then\n'
                  '      receipt_result := receipt_result || '
                  "jsonb_build_object('converged', true);\n"
                  '    end if;\n'
            : '',
      )
      ..writeln(
        '    insert into public.local_entity_operation_receipts '
        '(operation_id, user_id, entity_type, entity_id, result) values '
        "(operation_uuid, auth.uid(), '${spec.className}', "
        'canonical.${spec.idField.columnName}, receipt_result);',
      )
      ..writeln('    results := results || jsonb_build_array(receipt_result);')
      ..writeln('  end loop;')
      ..writeln('  return public.settle_local_entity_push(results);')
      ..writeln('end;')
      ..writeln('\$\$;');
  }
  if (!includePull) {
    if (supportedOperations.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln(
          'revoke all on function public.upcast_${spec.tableName}_operation(jsonb) '
          'from $supabaseApiRoles;',
        );
      if (spec.hasStateMutations) {
        buffer.writeln(
          'revoke all on function public.apply_${spec.tableName}_patch('
          'uuid, bigint, text, jsonb) from $supabaseApiRoles;',
        );
      }
      buffer
        ..writeln(
          'revoke all on function public.push_${spec.tableName}_operations(jsonb) '
          'from $supabaseApiRoles;',
        )
        ..writeln(
          'grant execute on function public.push_${spec.tableName}_operations('
          'jsonb) to authenticated;',
        );
    }
    return;
  }
  buffer
    ..writeln()
    ..writeln(
      'create or replace function public.pull_${spec.tableName}_changes('
      'p_after_sequence bigint)',
    )
    ..writeln('returns jsonb')
    ..writeln('language plpgsql')
    ..writeln('security definer')
    ..writeln("set search_path = ''")
    ..writeln('stable')
    ..writeln('as \$\$')
    ..writeln('declare')
    ..writeln("  page jsonb := '[]'::jsonb;")
    ..writeln('  page_count integer;')
    ..writeln('  next_cursor bigint;')
    ..writeln('begin')
    ..writeln('  if auth.uid() is null then')
    ..writeln(
      "    raise exception 'Authentication required' using errcode = '42501';",
    )
    ..writeln('  end if;')
    ..writeln('  if public.is_agent_request() then')
    ..writeln(
      "    raise exception 'Agents read through run_agent_tool' "
      "using errcode = '42501';",
    )
    ..writeln('  end if;')
    ..writeln(
      "  select coalesce(jsonb_agg(jsonb_build_object('sequence', visible.sequence, "
      "'record', visible.record, 'server_version', visible.server_version, "
      "'operation_id', visible.operation_id, 'is_revocation', "
      "visible.is_revocation) order by visible.sequence), '[]'::jsonb)",
    )
    ..writeln('  into page')
    ..writeln('  from (')
    ..writeln(
      '    select changes.sequence, changes.record, changes.server_version, '
      'changes.operation_id, '
      '(changes.is_revocation and changes.audience_user_id = auth.uid()) '
      'as is_revocation',
    )
    ..writeln('    from public.local_entity_changes changes')
    ..writeln(
      '    join public.${spec.tableName} entity on '
      'entity.${spec.idField.columnName} = changes.entity_id',
    )
    ..writeln(
      "    where changes.entity_type = '${spec.className}' "
      'and changes.sequence > p_after_sequence '
      'and changes.sequence < $stagedChangeSequenceFloor '
      'and ((changes.audience_user_id is null and '
      '(${_rpcAuthorizationExpression(spec, RlsOperation.select, 'entity.${spec.idField.columnName}')})) '
      'or changes.audience_user_id = auth.uid())',
    )
    ..writeln('    order by changes.sequence')
    ..writeln('    limit 500')
    ..writeln('  ) visible;')
    ..writeln('  page_count := jsonb_array_length(page);')
    ..writeln('  if page_count = 500 then')
    ..writeln(
      "    next_cursor := (page -> (page_count - 1) ->> 'sequence')::bigint;",
    )
    ..writeln('  else')
    ..writeln(
      '    select coalesce(max(changes.sequence), p_after_sequence) into next_cursor '
      'from public.local_entity_changes changes '
      'where changes.sequence < $stagedChangeSequenceFloor;',
    )
    ..writeln('  end if;')
    ..writeln(
      "  return jsonb_build_object('changes', page, 'nextSequence', next_cursor, "
      "'hasMore', page_count = 500);",
    )
    ..writeln('end;')
    ..writeln('\$\$;')
    ..writeln()
    ..writeln(
      'revoke all on function public.upcast_${spec.tableName}_operation(jsonb) '
      'from $supabaseApiRoles;',
    );
  if (spec.hasStateMutations) {
    buffer.writeln(
      'revoke all on function public.apply_${spec.tableName}_patch('
      'uuid, bigint, text, jsonb) from $supabaseApiRoles;',
    );
  }
  buffer
    ..writeln(
      'revoke all on function public.push_${spec.tableName}_operations(jsonb) '
      'from $supabaseApiRoles;',
    )
    ..writeln(
      'revoke all on function public.pull_${spec.tableName}_changes(bigint) '
      'from $supabaseApiRoles;',
    )
    ..writeln(
      'grant execute on function public.push_${spec.tableName}_operations('
      'jsonb) to authenticated;',
    )
    ..writeln(
      'grant execute on function public.pull_${spec.tableName}_changes(bigint) '
      'to authenticated;',
    );
}

String _transitionValidationSql(EntitySpec spec) {
  final sections = <String>[];
  for (final field in spec.fields.where(
    (candidate) => candidate.transitions.isNotEmpty,
  )) {
    final next = '(${_jsonCast("p_patch -> '${field.name}'", field)})';
    final allowed = field.transitions
        .map((transition) {
          // An unrestricted edge inherits every update grant, including the
          // one a relationship elsewhere in the graph gives on this entity.
          final principals = transition.principals.isEmpty
              ? {
                  ...spec.security.grants
                      .where((grant) => grant.operation == RlsOperation.update)
                      .map((grant) => grant.principal),
                  if (spec.relationshipAccessOperations.contains(
                    RlsOperation.update,
                  ))
                    RlsPrincipal.relationship,
                }
              : transition.principals;
          final blockers = transition.relationshipBlockers;
          final actor = principals
              .map((principal) {
                final granted = principalByIdExpression(
                  spec,
                  principal,
                  'p_id',
                  operation: RlsOperation.update,
                );
                if (blockers.isEmpty ||
                    principal != RlsPrincipal.relationship) {
                  return granted;
                }
                final blocked = blockers
                    .map((blocker) => activeReferrerExistsSql(blocker, 'p_id'))
                    .join(' or ');
                return '($granted and not ($blocked))';
              })
              .toSet()
              .join(' or ');
          return '(current_row.${field.columnName} = '
              "${_sqlLiteral(transition.fromWire)} and $next = "
              '${_sqlLiteral(transition.toWire)} and ($actor))';
        })
        .join(' or ');
    sections.add('''
  if p_operation = 'patch' and p_patch ? '${field.name}'
     and current_row.${field.columnName} is distinct from $next
     and not ($allowed) then
    raise exception 'State transition is not allowed' using errcode = '23514';
  end if;''');
  }
  return sections.join('\n');
}

/// Whether a row [referrer] describes references the row [id].
String activeReferrerExistsSql(
  ActiveReferrerSpec referrer,
  String id, {
  int depth = 0,
}) {
  final alias = 'blocker${depth == 0 ? '' : '_$depth'}';
  final exists =
      'exists (select 1 from public.${referrer.tableName} $alias where '
      '${_activeReferrerConditions(referrer, id, alias, depth)})';
  final unless = referrer.unless;
  return unless == null
      ? exists
      : '($exists and not '
            '${activeReferrerExistsSql(unless, id, depth: depth + 1)})';
}

/// The first row of [referrer] active for the row [id], as a select.
String activeReferrerSelectSql(ActiveReferrerSpec referrer, String id) {
  final unless = referrer.unless;
  return 'select blocker.* from public.${referrer.tableName} blocker where '
      '${_activeReferrerConditions(referrer, id, 'blocker', 0)}'
      '${unless == null ? '' : ' and not ${activeReferrerExistsSql(unless, id, depth: 1)}'}';
}

String _activeReferrerConditions(
  ActiveReferrerSpec referrer,
  String id,
  String alias,
  int depth,
) {
  final through = referrer.through;
  final throughAlias = 'blocker_${depth + 1}';
  return [
    if (through == null)
      '$alias.${referrer.columnName} = $id'
    else
      '$alias.${referrer.columnName} in (select '
          '$throughAlias.${through.idColumnName} from '
          'public.${through.tableName} $throughAlias where '
          '${_activeReferrerConditions(through, id, throughAlias, depth + 1)})',
    if (referrer.statusColumnName case final status?)
      '$alias.$status in '
          '(${referrer.activeWireStates.map(_sqlLiteral).join(', ')})',
    if (referrer.deletedAtColumnName case final deletedAt?)
      '$alias.$deletedAt is null',
  ].join(' and ');
}

String _fieldUpdateAuthorizationSql(EntitySpec spec) {
  final sections = <String>[];
  for (final field in spec.fields.where(
    (candidate) => candidate.updatePrincipals.isNotEmpty,
  )) {
    final allowed = field.updatePrincipals
        .map(
          (principal) => principalByIdExpression(
            spec,
            principal,
            'p_id',
            operation: RlsOperation.update,
          ),
        )
        .toSet()
        .join(' or ');
    sections.add('''
  if p_operation = 'patch' and p_patch ? '${field.name}'
     and not ($allowed) then
    raise exception 'Field update access denied' using errcode = '42501';
  end if;''');
  }
  return sections.join('\n');
}

String _actionValidationSql(EntitySpec spec) {
  if (spec.guardedActions.isEmpty) return '';
  final sections = <String>[];
  final actionFields =
      spec.guardedActions.expand(spec.guardedActionFields).toSet().toList()
        ..sort();
  for (final fieldName in actionFields) {
    final matchingActions = spec.guardedActions.where(
      (action) => spec.guardedActionFields(action).contains(fieldName),
    );
    final allowed = matchingActions
        .map((action) {
          final keys = action.targetFields.map((name) => "'$name'").join(', ');
          final conditions = <String>["p_patch ?& array[$keys]::text[]"];
          for (final assignment in action.assignments) {
            final field = spec.fields.singleWhere(
              (field) => field.name == assignment.fieldName,
            );
            final source = "p_patch -> '${field.name}'";
            conditions.add(switch (assignment.kind) {
              ActionValueKind.literal =>
                '(${_jsonCast(source, field)}) is not distinct from '
                    '${_sqlLiteral(field.isEnum ? snakeCase(assignment.literal! as String) : assignment.literal)}',
              ActionValueKind.clockNow =>
                "$source <> 'null'::jsonb${field.nullable ? ' and (current_row.${field.columnName} is null or current_row.${field.columnName} is not distinct from (${_jsonCast(source, field)}))' : ''}",
              ActionValueKind.clear => "$source = 'null'::jsonb",
              // Only the authenticated account, or the one already there.
              ActionValueKind.actor =>
                "$source <> 'null'::jsonb and "
                    "${field.nullable ? '((current_row.${field.columnName} is null and (${_jsonCast(source, field)}) = auth.uid()) or current_row.${field.columnName} is not distinct from (${_jsonCast(source, field)}))' : '(${_jsonCast(source, field)}) = auth.uid()'}",
            });
          }
          return '(${conditions.join(' and ')})';
        })
        .join(' or ');
    sections.add('''
  if p_operation = 'patch' and p_patch ? '$fieldName'
     and not ($allowed) then
    raise exception 'Patch does not match a declared entity action' using errcode = '22023';
  end if;''');
  }
  return sections.join('\n');
}

String _initialStateValidationSql(
  EntitySpec spec,
  String patchExpression, {
  required String indent,
}) {
  final sections = <String>[];
  for (final field in spec.fields.where(
    (candidate) => candidate.transitions.isNotEmpty,
  )) {
    final value = _jsonCast("$patchExpression -> '${field.name}'", field);
    sections.add(
      '''${indent}if ($value) is distinct from ${_sqlLiteral(field.persistedDefaultValue)} then
$indent  raise exception 'Invalid initial workflow state' using errcode = '23514';
${indent}end if;''',
    );
  }
  return sections.join('\n');
}

/// A value only another principal may change, such as a participant's own
/// consent, starts at its default: its creator cannot choose it for them.
String _foreignInitialValueValidationSql(
  EntitySpec spec,
  String patchExpression, {
  required String indent,
}) => spec.fields
    .where(
      (field) =>
          field.updatePrincipals.isNotEmpty &&
          !field.updatePrincipals.contains(RlsPrincipal.owner) &&
          field.transitions.isEmpty &&
          field.defaultValue != null,
    )
    .map((field) {
      final value = _jsonCast("$patchExpression -> '${field.name}'", field);
      final expected = _sqlLiteral(field.persistedDefaultValue);
      return '''${indent}if ($value) is distinct from $expected then
$indent  raise exception 'Invalid initial value for ${field.name}' using errcode = '23514';
${indent}end if;''';
    })
    .join('\n');

String _actionInitialStateValidationSql(
  EntitySpec spec,
  String patchExpression, {
  required String indent,
}) {
  final fields = spec.fields.where(
    (field) =>
        spec.isFixedActionTarget(field) &&
        field.transitions.isEmpty &&
        (field.nullable || field.defaultValue != null),
  );
  return fields
      .map((field) {
        final value = _jsonCast("$patchExpression -> '${field.name}'", field);
        final expected = _sqlLiteral(field.persistedDefaultValue);
        return '''${indent}if ($value) is distinct from $expected then
$indent  raise exception 'Invalid initial entity action state' using errcode = '23514';
${indent}end if;''';
      })
      .join('\n');
}

/// SQL deciding whether the caller holds [principal]'s access to row [idExpression].
String principalByIdExpression(
  EntitySpec spec,
  RlsPrincipal principal,
  String idExpression, {
  RlsOperation operation = RlsOperation.select,
}) => switch (principal) {
  RlsPrincipal.owner => 'public.is_${spec.tableName}_owner($idExpression)',
  RlsPrincipal.participant =>
    'public.is_${spec.tableName}_participant($idExpression)',
  RlsPrincipal.collaborator =>
    '${_collaboratorFunction(spec.tableName, spec.security.collaboration, write: operation != RlsOperation.select)}'
        '($idExpression)',
  RlsPrincipal.reference =>
    operation != RlsOperation.select && _separatesReferenceWrites(spec)
        ? 'public.is_${spec.tableName}_reference_write($idExpression)'
        : 'public.is_${spec.tableName}_reference($idExpression)',
  RlsPrincipal.relationship =>
    'public.is_${spec.tableName}_relationship_${operation.name}('
        '$idExpression)',
  RlsPrincipal.authenticated => 'auth.uid() is not null',
  RlsPrincipal.editor =>
    'public.${targetEditorFunction(spec.tableName)}($idExpression)',
};

/// For a patch from before [version] that takes a declared action giving a
/// field introduced at [version] a fixed value, the value the action gives
/// it, so an older client's action still has its declared shape. The most
/// specific action, the one with the most fields, decides.
List<String> _upcastActionValuesSql(EntitySpec spec, int version) {
  bool retained(String name) =>
      spec.fields
          .singleWhere((field) => field.name == name)
          .sinceProtocolVersion <
      version;
  final lines = <String>[];
  for (final field in spec.fields.where(
    (field) => field.sinceProtocolVersion == version,
  )) {
    final candidates =
        [
          for (final action in spec.guardedActions)
            for (final assignment in action.assignments)
              if (assignment.fieldName == field.name &&
                  assignment.kind != ActionValueKind.clockNow &&
                  action.targetFields.any(retained))
                (action: action, assignment: assignment),
        ]..sort(
          (left, right) => right.action.targetFields.length.compareTo(
            left.action.targetFields.length,
          ),
        );
    if (candidates.isEmpty) continue;
    final branches = <String>[];
    for (final (:action, :assignment) in candidates) {
      final keys = action.targetFields
          .where(retained)
          .map((name) => "'$name'")
          .join(', ');
      final conditions = ["(p_operation -> 'patch') ?& array[$keys]::text[]"];
      for (final other in action.assignments.where(
        (other) => retained(other.fieldName),
      )) {
        final otherField = spec.fields.singleWhere(
          (candidate) => candidate.name == other.fieldName,
        );
        final source = "p_operation -> 'patch' -> '${otherField.name}'";
        conditions.add(switch (other.kind) {
          ActionValueKind.literal =>
            '(${_jsonCast(source, otherField)}) is not distinct from '
                '${_sqlLiteral(otherField.isEnum ? snakeCase(other.literal! as String) : other.literal)}',
          ActionValueKind.clockNow ||
          ActionValueKind.actor => "$source <> 'null'::jsonb",
          ActionValueKind.clear => "$source = 'null'::jsonb",
        });
      }
      final value = switch (assignment.kind) {
        ActionValueKind.literal => _jsonbLiteral(
          field.isEnum
              ? snakeCase(assignment.literal! as String)
              : assignment.literal,
        ),
        ActionValueKind.actor => 'to_jsonb(auth.uid())',
        ActionValueKind.clear => "'null'::jsonb",
        ActionValueKind.clockNow => throw StateError('Not a fixed value.'),
      };
      branches.add(
        "      ${branches.isEmpty ? 'if' : 'elsif'} ${conditions.join(' and ')} then\n"
        "        p_operation := jsonb_set(p_operation, '{patch,${field.name}}', "
        '$value, true);',
      );
    }
    lines
      ..add(
        "    if p_operation ->> 'operation' = 'patch' and not "
        "((p_operation -> 'patch') ? '${field.name}') then",
      )
      ..addAll(branches)
      ..add('      end if;')
      ..add('    end if;');
  }
  return lines;
}

void _emitProtocolUpcaster(StringBuffer buffer, EntitySpec spec) {
  final actionValues = {
    for (var version = 2; version <= spec.protocolVersion; version++)
      version: _upcastActionValuesSql(spec, version),
  };
  // The acting account is read from the session, so the upcast is stable.
  final readsActor = actionValues.values.any(
    (lines) => lines.any((line) => line.contains('auth.uid()')),
  );
  buffer
    ..writeln()
    ..writeln(
      'create or replace function public.upcast_${spec.tableName}_operation('
      'p_operation jsonb)',
    )
    ..writeln('returns jsonb')
    ..writeln('language plpgsql')
    ..writeln(readsActor ? 'stable' : 'immutable')
    ..writeln("set search_path = ''")
    ..writeln('as \$\$')
    ..writeln('declare')
    ..writeln('  current_version integer;')
    ..writeln('begin')
    ..writeln(
      "  current_version := coalesce((p_operation ->> 'protocolVersion')::integer, 0);",
    )
    ..writeln(
      '  if current_version < 1 or current_version > ${spec.protocolVersion} then',
    )
    ..writeln(
      "    raise exception 'Unsupported protocol version' using errcode = '22023';",
    )
    ..writeln('  end if;')
    ..writeln("  if jsonb_typeof(p_operation -> 'patch') <> 'object' then")
    ..writeln(
      "    raise exception 'Patch must be an object' using errcode = '22023';",
    )
    ..writeln('  end if;');

  for (var version = 2; version <= spec.protocolVersion; version++) {
    buffer.writeln('  if current_version < $version then');
    for (final field in spec.fields.where(
      (field) => field.sinceProtocolVersion == version && field.inCreatePayload,
    )) {
      final renamedFrom = field.renamedFrom;
      if (renamedFrom != null) {
        buffer
          ..writeln(
            "    if (p_operation -> 'patch') ? '$renamedFrom' and not "
            "((p_operation -> 'patch') ? '${field.name}') then",
          )
          ..writeln(
            "      p_operation := jsonb_set(p_operation, '{patch,${field.name}}', "
            "p_operation -> 'patch' -> '$renamedFrom', true);",
          )
          ..writeln('    end if;');
        buffer.writeln(
          "    p_operation := jsonb_set(p_operation, '{patch}', "
          "(p_operation -> 'patch') - '$renamedFrom');",
        );
      }
      if (!spec.isCommandOnly(field)) {
        final defaultValue =
            field.persistedDefaultValue ?? (field.nullable ? null : null);
        buffer
          ..writeln(
            "    if p_operation ->> 'operation' = 'create' and not "
            "((p_operation -> 'patch') ? '${field.name}') then",
          )
          ..writeln(
            "      p_operation := jsonb_set(p_operation, '{patch,${field.name}}', "
            '${_jsonbLiteral(defaultValue)}, true);',
          )
          ..writeln('    end if;');
      }
    }
    actionValues[version]!.forEach(buffer.writeln);
    buffer
      ..writeln(
        "    p_operation := jsonb_set(p_operation, '{protocolVersion}', "
        "'$version'::jsonb, true);",
      )
      ..writeln('    current_version := $version;')
      ..writeln('  end if;');
  }
  buffer
    ..writeln('  return p_operation;')
    ..writeln('end;')
    ..writeln('\$\$;');
}

String _currentRowOwnerExpression(EntitySpec spec, String idExpression) =>
    '(select current_owner.${spec.ownerField.columnName} '
    'from public.${spec.tableName} current_owner '
    'where current_owner.${spec.idField.columnName} = $idExpression)';

/// [rowOwnerExpression] is the owner of the row being written. A reference
/// that is an access target shares its row with the readers of this row, so
/// only the target's owner, or a writer keeping the target with the row's
/// owner, may name it: reading a row never grants sharing it onward.
///
/// [movedIdExpression] is the existing row being written, if any. Everyone
/// above a row inheriting collaboration shares it, so a writer who does not
/// own it may only move it under rows of its owner or of the owners already
/// above it. Otherwise a collaborator could take the row under one of their
/// own and keep it once their access ends.
String _referenceValidation(
  EntitySpec spec,
  String patchExpression, {
  required String rowOwnerExpression,
  required String indent,
  String? movedIdExpression,
}) {
  final lines = <String>[];
  for (final field in spec.fields) {
    final reference = field.reference;
    if (reference == null) continue;
    final id = "($patchExpression ->> '${field.name}')::uuid";
    final isWorkflowMembershipTarget =
        reference.targetCollaboration?.isWorkflow == true &&
        reference.targetCollaboration!.membershipTable == spec.tableName;
    final requiresOwnerReference =
        field.isComposition || isWorkflowMembershipTarget;
    final readable = requiresOwnerReference
        ? [
            _targetPrincipalByIdExpression(reference, RlsPrincipal.owner, id),
            if (isWorkflowMembershipTarget &&
                spec.editorTargetField?.name == field.name)
              targetEditorByIdExpression(reference, id),
          ].join(' or ')
        : _targetReadableByIdExpression(reference, id);
    final sharesTarget =
        field.isAccessTarget &&
        !requiresOwnerReference &&
        !field.isOwnerReference &&
        field.accessTargetThroughColumnName == null;
    final allowed = sharesTarget
        ? '($readable) and ('
              '${_targetPrincipalByIdExpression(reference, RlsPrincipal.owner, id)} '
              'or (select target.${reference.targetOwnerColumnName} '
              'from public.${reference.targetTableName} target '
              'where target.${EntityConventions.idColumnName} = $id) '
              '= $rowOwnerExpression)'
        : movedIdExpression != null &&
              field == spec.collaborationInheritingParentField
        ? '($readable) and ($rowOwnerExpression = auth.uid() or not exists ('
              'select 1 from public.${spec.tableName} above where '
              'above.${spec.idField.columnName} in (select public.'
              '${lineageFunction(spec.tableName)}($id)) and '
              'above.${spec.ownerField.columnName} <> $rowOwnerExpression and '
              'above.${spec.ownerField.columnName} not in (select public.'
              '${ancestorOwnersFunction(spec.tableName)}($movedIdExpression))))'
        : readable;
    lines
      ..add(
        "$indent"
        "if ($patchExpression) ? '${field.name}' "
        "and jsonb_typeof($patchExpression -> '${field.name}') <> 'null' "
        'and not ($allowed) then',
      )
      ..add(
        "$indent  raise exception 'Referenced entity access denied' "
        "using errcode = '42501';",
      )
      ..add(
        '$indent'
        'end if;',
      );
  }
  return lines.join('\n');
}

String _workflowMembershipCreateValidationSql(
  EntitySpec spec,
  String patchExpression, {
  required String indent,
}) {
  final membership = spec.workflowMembership;
  if (membership == null) return '';
  // The row owner is the target's owner, whoever invites for them.
  return '''${indent}if ($patchExpression ->> '${membership.participant.name}')::uuid = ($patchExpression ->> '${spec.ownerField.name}')::uuid then
$indent  raise exception 'Owner is already a collaborator' using errcode = '22023';
${indent}end if;''';
}

String postgresType(FieldSpec field) => switch (field.sqlType) {
  SqlType.text => 'text',
  SqlType.uuid => 'uuid',
  SqlType.boolean => 'boolean',
  SqlType.integer => 'bigint',
  SqlType.real => 'double precision',
  SqlType.date => 'date',
  SqlType.timestampWithTimeZone => 'timestamptz',
};

String _jsonCast(String expression, FieldSpec field) {
  return switch (field.sqlType) {
    SqlType.text => "$expression #>> '{}'",
    SqlType.uuid => "($expression #>> '{}')::uuid",
    SqlType.boolean => "($expression #>> '{}')::boolean",
    SqlType.integer => "($expression #>> '{}')::bigint",
    SqlType.real => "($expression #>> '{}')::double precision",
    SqlType.date => "($expression #>> '{}')::date",
    SqlType.timestampWithTimeZone => "($expression #>> '{}')::timestamptz",
  };
}

String _jsonbLiteral(Object? value) {
  final encoded = jsonEncode(value).replaceAll("'", "''");
  return "'$encoded'::jsonb";
}

String _sqlLiteral(Object? value) => switch (value) {
  null => 'null',
  final bool value => value ? 'true' : 'false',
  final num value => value.toString(),
  final String value => "'${value.replaceAll("'", "''")}'",
  _ => throw StateError('Unsupported SQL default: $value'),
};

String _sqlDefaultLiteral(FieldSpec field) =>
    _sqlLiteral(field.persistedDefaultValue);

/// A pull advances its cursor past every committed sequence, so no sequence
/// may commit after a later one. Writers append to the log concurrently with
/// staged sequences, and only commit one transaction at a time: under the
/// change-log lock, which they then hold until commit, they renumber their
/// staged rows in the order they wrote them, and their addressing follows. A
/// receipt quoting a staged sequence is rewritten with it, and one whose row a
/// later change of the same transaction superseded takes the last sequence
/// committed with it.
///
/// A push commits its sequences as it answers, so its results quote them.
/// Everything else, including a push nested in another function after
/// `nodus.change_sequences` is set to `at_commit`, commits them through the
/// deferred trigger.
const _changeSequencingSql =
    '''
create sequence if not exists public.local_entity_changes_staged_sequence
as bigint minvalue $stagedChangeSequenceFloor start with $stagedChangeSequenceFloor;
revoke all on sequence public.local_entity_changes_staged_sequence from $supabaseApiRoles;

create or replace function public.stage_local_entity_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as \$\$
begin
  new.sequence := pg_catalog.nextval('public.local_entity_changes_staged_sequence');
  return new;
end;
\$\$;
revoke all on function public.stage_local_entity_change() from $supabaseApiRoles;
drop trigger if exists local_entity_changes_stage on public.local_entity_changes;
create trigger local_entity_changes_stage
before insert on public.local_entity_changes
for each row execute function public.stage_local_entity_change();

create or replace function public.local_entity_committed_result(
  p_result jsonb,
  p_sequences jsonb
) returns jsonb
language sql
immutable
set search_path = ''
as \$\$
  select p_result
    || case when p_sequences ? (p_result ->> 'sequence')
      then pg_catalog.jsonb_build_object(
        'sequence', p_sequences -> (p_result ->> 'sequence')
      )
      else '{}'::jsonb end
    || case when pg_catalog.jsonb_typeof(p_result -> 'relatedChanges') = 'array'
      then pg_catalog.jsonb_build_object('relatedChanges', (
        select coalesce(pg_catalog.jsonb_agg(
          case when p_sequences ? (related.value ->> 'sequence')
            then related.value || pg_catalog.jsonb_build_object(
              'sequence', p_sequences -> (related.value ->> 'sequence')
            )
            else related.value end
          order by related.ordinality
        ), '[]'::jsonb)
        from pg_catalog.jsonb_array_elements(p_result -> 'relatedChanges')
          with ordinality related
      ))
      else '{}'::jsonb end;
\$\$;
revoke all on function public.local_entity_committed_result(jsonb, jsonb) from $supabaseApiRoles;

create or replace function public.local_entity_quoted_sequences(p_result jsonb)
returns setof bigint
language sql
immutable
set search_path = ''
as \$\$
  select (p_result ->> 'sequence')::bigint
  union all
  select (related.value ->> 'sequence')::bigint
  from pg_catalog.jsonb_array_elements(
    case when pg_catalog.jsonb_typeof(p_result -> 'relatedChanges') = 'array'
      then p_result -> 'relatedChanges'
      else '[]'::jsonb end
  ) related;
\$\$;
revoke all on function public.local_entity_quoted_sequences(jsonb) from $supabaseApiRoles;

create or replace function public.local_entity_last_quoted_sequence(
  p_result jsonb
) returns bigint
language sql
immutable
set search_path = ''
as \$\$
  select pg_catalog.max(quote.sequence)
  from public.local_entity_quoted_sequences(p_result) quote(sequence);
\$\$;
revoke all on function public.local_entity_last_quoted_sequence(jsonb) from $supabaseApiRoles;
create index if not exists local_entity_operation_receipts_staged_idx
on public.local_entity_operation_receipts (user_id)
where public.local_entity_last_quoted_sequence(result) >= $stagedChangeSequenceFloor;

-- Commits this transaction's staged changes up to p_through, or all of them,
-- and rewrites every receipt quoting them. Returns each staged sequence it
-- committed or rewrote with its committed one.
--
-- A transaction stages its changes in order, so nodus.committed_through keeps
-- the last one it committed: starting there spares each call the index entries
-- of every change before it, which stay until the transaction ends.
create or replace function public.commit_local_entity_changes(
  p_through bigint default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as \$\$
declare
  through bigint := coalesce(p_through, 9223372036854775807);
  committed_through bigint := coalesce(
    nullif(pg_catalog.current_setting('nodus.committed_through', true), '')::bigint,
    0
  );
  staged bigint[];
  committed bigint[] := '{}';
  quoted bigint[];
  staged_sequence bigint;
  committed_sequence bigint;
  sequences jsonb;
begin
  select coalesce(pg_catalog.array_agg(changes.sequence order by changes.sequence), '{}')
  into staged
  from public.local_entity_changes changes
  where changes.sequence
    between greatest(committed_through + 1, $stagedChangeSequenceFloor) and through;
  select coalesce(pg_catalog.array_agg(distinct quote.sequence), '{}')
  into quoted
  from public.local_entity_operation_receipts receipt
  cross join lateral public.local_entity_quoted_sequences(receipt.result)
    quote(sequence)
  where public.local_entity_last_quoted_sequence(receipt.result)
      >= $stagedChangeSequenceFloor
    and quote.sequence between $stagedChangeSequenceFloor and through;
  if pg_catalog.cardinality(staged) = 0 and pg_catalog.cardinality(quoted) = 0 then
    return '{}'::jsonb;
  end if;
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('nodus.local_entity_changes', 0)
  );
  foreach staged_sequence in array staged loop
    update public.local_entity_changes changes
    set sequence = default
    where changes.sequence = staged_sequence
    returning changes.sequence into committed_sequence;
    committed := committed || committed_sequence;
  end loop;
  if pg_catalog.cardinality(staged) = 0 then
    committed_sequence := pg_catalog.nextval(
      pg_catalog.pg_get_serial_sequence('public.local_entity_changes', 'sequence')
    );
  else
    perform pg_catalog.set_config(
      'nodus.committed_through',
      staged[pg_catalog.cardinality(staged)]::text,
      true
    );
  end if;
  -- A quoted change superseded within its transaction has no row left, and
  -- takes the last sequence committed with it.
  select pg_catalog.jsonb_object_agg(
    mapping.staged_value::text,
    mapping.committed_value
  )
  into sequences
  from (
    select written.staged_value, written.committed_value
    from rows from (pg_catalog.unnest(staged), pg_catalog.unnest(committed))
      written(staged_value, committed_value)
    union
    select quote.sequence, committed_sequence
    from pg_catalog.unnest(quoted) quote(sequence)
    where quote.sequence <> all(staged)
  ) mapping;
  if pg_catalog.cardinality(quoted) > 0 then
    update public.local_entity_operation_receipts receipt
    set result = public.local_entity_committed_result(receipt.result, sequences)
    where public.local_entity_last_quoted_sequence(receipt.result)
        >= $stagedChangeSequenceFloor
      and exists (
        select 1
        from public.local_entity_quoted_sequences(receipt.result) quote(sequence)
        where quote.sequence between $stagedChangeSequenceFloor and through
      );
  end if;
  return sequences;
end;
\$\$;
revoke all on function public.commit_local_entity_changes(bigint) from $supabaseApiRoles;

-- Fires after every trigger that addresses the row, so it commits only the
-- rows written up to this one: under immediate constraints the rows a
-- statement wrote after it are still to be addressed.
create or replace function public.commit_local_entity_changes_at_commit()
returns trigger
language plpgsql
security definer
set search_path = ''
as \$\$
begin
  if new.sequence > coalesce(
    nullif(pg_catalog.current_setting('nodus.committed_through', true), '')::bigint,
    0
  ) then
    perform public.commit_local_entity_changes(new.sequence);
  end if;
  return null;
end;
\$\$;
revoke all on function public.commit_local_entity_changes_at_commit() from $supabaseApiRoles;
drop trigger if exists local_entity_changes_commit on public.local_entity_changes;
create constraint trigger local_entity_changes_commit
after insert on public.local_entity_changes
deferrable initially deferred
for each row execute function public.commit_local_entity_changes_at_commit();

create or replace function public.settle_local_entity_push(p_results jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as \$\$
declare
  sequences jsonb;
begin
  if pg_catalog.current_setting('nodus.change_sequences', true) = 'at_commit' then
    return p_results;
  end if;
  sequences := public.commit_local_entity_changes();
  if sequences = '{}'::jsonb then
    return p_results;
  end if;
  return (
    select coalesce(pg_catalog.jsonb_agg(
      public.local_entity_committed_result(result.value, sequences)
      order by result.ordinality
    ), '[]'::jsonb)
    from pg_catalog.jsonb_array_elements(p_results) with ordinality result
  );
end;
\$\$;
revoke all on function public.settle_local_entity_push(jsonb) from $supabaseApiRoles;
''';

/// Wakes each recipient's devices once per transaction through a private
/// Realtime Broadcast on `nodus:<user id>`, which the
/// `realtime.messages` policy lets only that account join. A broadcast costs
/// one message per recipient when a change is recorded, where listening to
/// table changes keeps Realtime polling the write-ahead log. Signals are a
/// latency hint, so a database without Realtime records changes unsignalled.
const _changeSignalSql =
    '''
create or replace function public.signal_local_entity_change_recipients()
returns trigger
language plpgsql
security definer
set search_path = ''
as \$\$
declare
  recipient uuid;
  signalled text := coalesce(
    pg_catalog.current_setting('nodus.signalled_recipients', true),
    ''
  );
begin
  if pg_catalog.to_regprocedure('realtime.send(jsonb, text, text, boolean)')
      is null then
    return null;
  end if;
  for recipient in select distinct added.user_id from added loop
    if pg_catalog.strpos(signalled, recipient::text) = 0 then
      signalled := signalled || recipient::text || ',';
      perform realtime.send(
        '{}'::jsonb,
        'change',
        'nodus:' || recipient::text,
        true
      );
    end if;
  end loop;
  perform pg_catalog.set_config('nodus.signalled_recipients', signalled, true);
  return null;
end;
\$\$;
revoke all on function public.signal_local_entity_change_recipients() from $supabaseApiRoles;
drop trigger if exists local_entity_change_recipients_signal
on public.local_entity_change_recipients;
create trigger local_entity_change_recipients_signal
after insert on public.local_entity_change_recipients
referencing new table as added
for each statement execute function public.signal_local_entity_change_recipients();
''';

/// A snapshot addressed to one account, published when it gained access,
/// says what the entity was then. Once a later change of the entity is
/// addressed to that account, the account pulls it after the snapshot with
/// the same or a newer version, so the snapshot only costs every device that
/// has not pulled it yet a row to read; it goes. A revocation stays: the
/// change after it can leave the log, such as with its departed owner, and
/// nothing else would then tell the account the entity is gone.
const _changeSupersessionSql =
    '''
create or replace function public.supersede_local_entity_audience_changes()
returns trigger
language plpgsql
security definer
set search_path = ''
as \$\$
begin
  delete from public.local_entity_changes superseded
  using added
  join public.local_entity_changes addressed
    on addressed.sequence = added.sequence
  where addressed.audience_user_id is null
    and not superseded.is_revocation
    and superseded.entity_type = addressed.entity_type
    and superseded.entity_id = addressed.entity_id
    and superseded.audience_user_id = added.user_id
    and superseded.sequence < addressed.sequence;
  return null;
end;
\$\$;
revoke all on function public.supersede_local_entity_audience_changes() from $supabaseApiRoles;
drop trigger if exists local_entity_change_recipients_supersede
on public.local_entity_change_recipients;
create trigger local_entity_change_recipients_supersede
after insert on public.local_entity_change_recipients
referencing new table as added
for each statement execute function public.supersede_local_entity_audience_changes();
''';
