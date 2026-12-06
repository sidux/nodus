import 'package:nodus/nodus.dart';
import 'package:source_gen/source_gen.dart';

import 'model.dart';

/// An [AcyclicSpec] checked against its link entity and the entity it links.
final class ResolvedAcyclic {
  ResolvedAcyclic._(this.link, this.target, this.from, this.to);

  factory ResolvedAcyclic.of(EntitySpec link, EntityGraphSpec graph) {
    final spec = link.acyclic!;
    FieldSpec field(String name) =>
        link.fields.where((field) => field.name == name).firstOrNull ??
        (throw InvalidGenerationSourceError(
          'Acyclic names `$name`, which is not a field of ${link.className}.',
        ));
    final from = field(spec.fromFieldName);
    final to = field(spec.toFieldName);
    final targetClass = from.reference?.targetClassName;
    if (targetClass == null || to.reference?.targetClassName != targetClass) {
      throw InvalidGenerationSourceError(
        'Acyclic links two references to the same entity: '
        '${link.className}.${from.name} and ${to.name}.',
      );
    }
    if (link.activeField == null) {
      throw InvalidGenerationSourceError(
        'Acyclic needs an Activatable link: ${link.className}.',
      );
    }
    final target = graph.entities.singleWhere(
      (entity) => entity.className == targetClass,
    );
    if (spec.hierarchyMessage != null && target.hierarchyParentField == null) {
      throw InvalidGenerationSourceError(
        'Acyclic.hierarchy needs a hierarchy on $targetClass.',
      );
    }
    if (spec.throughHierarchy && spec.hierarchyMessage == null) {
      throw InvalidGenerationSourceError(
        'Acyclic.throughHierarchy needs Acyclic.hierarchy: ${link.className}.',
      );
    }
    if (spec.topCycleMessage != null && spec.hierarchyMessage == null) {
      throw InvalidGenerationSourceError(
        'Acyclic.topCycle needs Acyclic.hierarchy: ${link.className}.',
      );
    }
    return ResolvedAcyclic._(link, target, from, to);
  }

  final EntitySpec link;
  final EntitySpec target;
  final FieldSpec from;
  final FieldSpec to;

  AcyclicSpec get spec => link.acyclic!;
  FieldSpec get active => link.activeField!;
  FieldSpec? get parent =>
      spec.hierarchyMessage == null ? null : target.hierarchyParentField;
  String get table => 'public.${link.tableName}';
  String get function => 'public.${link.tableName}_acyclic';
}

/// Generated `require<Link>` checks for every [Acyclic] link entity.
String emitAcyclicDart(EntityGraphSpec graph, String entityGraphName) {
  final buffer = StringBuffer();
  for (final entity in graph.entities) {
    if (entity.acyclic == null) continue;
    final rule = ResolvedAcyclic.of(entity, graph);
    final link = rule.link.className;
    final idType = 'LocalId<${rule.target.className}>';
    final from = rule.from.name;
    final to = rule.to.name;
    String refuse(String field, String message) =>
        'throw const EntityValidationException('
        "entityType: '$link', field: '$field', "
        'message: ${dartLiteral(message)});';
    buffer
      ..writeln()
      ..writeln('extension ${link}Rules on $entityGraphName {')
      ..writeln(
        '  /// Refuses a $link from [$from] to [$to] that the declared rule',
      )
      ..writeln('  /// forbids, before the target refuses it.')
      ..writeln(
        '  Future<void> require$link($idType $from, $idType $to) async {',
      );
    final parent = rule.parent;
    if (parent != null) {
      // A bounded set holds every row, so its ancestors are read in place.
      final parentOfNext = rule.target.cardinality == Cardinality.bounded
          ? '${rule.target.setAccessor}.byPresentId(next!)?.${parent.name};'
          : 'await ${rule.target.setAccessor}.loadPresentById(next!)'
                '.use<$idType?>((row) => row.${parent.name}, '
                'ifAbsent: () => null);';
      buffer
        ..writeln('    Future<Set<$idType>> ancestorsOf($idType id) async {')
        ..writeln('      final found = <$idType>{};')
        ..writeln('      $idType? next = id;')
        ..writeln('      while (true) {')
        ..writeln('        next = $parentOfNext')
        ..writeln('        if (next == null || !found.add(next)) return found;')
        ..writeln('      }')
        ..writeln('    }')
        ..writeln(
          '    if ((await ancestorsOf($from)).contains($to) || '
          '(await ancestorsOf($to)).contains($from)) {',
        )
        ..writeln('      ${refuse(to, rule.spec.hierarchyMessage!)}')
        ..writeln('    }');
    }
    buffer
      ..writeln('    final visited = <$idType>{$to};')
      ..writeln('    var frontier = {$to};')
      ..writeln('    while (frontier.isNotEmpty) {')
      ..writeln('      final next = await ${link}List.all(')
      ..writeln('        this,')
      ..writeln(
        '        where: ${link}Fields.$from.isIn(frontier) & '
        '${link}Fields.${rule.active.name}.equals(true),',
      )
      ..writeln(
        '      ).useAll((links) => {for (final link in links) link.$to});',
      )
      ..writeln('      if (next.contains($from)) {')
      ..writeln('        ${refuse(to, rule.spec.cycleMessage)}')
      ..writeln('      }')
      ..writeln('      frontier = next.difference(visited);')
      ..writeln('      visited.addAll(frontier);')
      ..writeln('    }');
    if (rule.spec.topCycleMessage case final message?) {
      final parentField = parent!.name;
      // A bounded set holds every row, so each is read in place.
      final rowOf = rule.target.cardinality == Cardinality.bounded
          ? 'async => switch (${rule.target.setAccessor}.byPresentId(id)) '
                '{null => null, final row => (parent: row.$parentField)}'
          : '=> ${rule.target.setAccessor}.loadPresentById(id)'
                '.use<({$idType? parent})?>('
                '(row) => (parent: row.$parentField), ifAbsent: () => null)';
      buffer
        ..writeln(
          '    // A link to a row under others leads to the row at their top,',
        )
        ..writeln('    // and only rows at the top lead on.')
        ..writeln('    Future<({$idType? parent})?> rowOf($idType id) $rowOf;')
        ..writeln('    final climbed = <$idType>{$to};')
        ..writeln('    var rows = {$to};')
        ..writeln('    while (rows.isNotEmpty) {')
        ..writeln('      final tops = <$idType>{};')
        ..writeln('      final next = <$idType>{};')
        ..writeln('      for (final id in rows) {')
        ..writeln('        switch (await rowOf(id)) {')
        ..writeln('          case (parent: null):')
        ..writeln('            tops.add(id);')
        ..writeln('          case (parent: final parent?):')
        ..writeln('            next.add(parent);')
        ..writeln('          case null:')
        ..writeln('        }')
        ..writeln('      }')
        ..writeln('      if (tops.contains($from)) {')
        ..writeln('        ${refuse(to, message)}')
        ..writeln('      }')
        ..writeln('      if (tops.isNotEmpty) {')
        ..writeln('        next.addAll(')
        ..writeln('          await ${link}List.all(')
        ..writeln('            this,')
        ..writeln(
          '            where: ${link}Fields.$from.isIn(tops) & '
          '${link}Fields.${rule.active.name}.equals(true),',
        )
        ..writeln(
          '          ).useAll((links) => {for (final link in links) link.$to}),',
        )
        ..writeln('        );')
        ..writeln('      }')
        ..writeln('      rows = next.difference(climbed);')
        ..writeln('      climbed.addAll(rows);')
        ..writeln('    }');
    }
    buffer
      ..writeln('  }')
      ..writeln('}');
  }
  return buffer.toString();
}

/// Trigger enforcing every [Acyclic] rule on each write that activates or
/// moves a link. With `throughHierarchy`, a cycle may mix links with rows
/// sitting under one another, so both are followed, and a second trigger
/// refuses moving a row under one it already leads to. They read
/// past row-level security, since a cycle may run through rows the writer
/// cannot see, and only ever refuse.
String emitAcyclicSql(EntityGraphSpec graph) {
  final buffer = StringBuffer();
  for (final entity in graph.entities) {
    if (entity.acyclic == null) continue;
    final rule = ResolvedAcyclic.of(entity, graph);
    final from = rule.from.columnName;
    final to = rule.to.columnName;
    final active = rule.active.columnName;
    final live = rule.link.hasSoftDeletableCapability
        ? ' and link.deleted_at is null'
        : '';
    final parent = rule.parent;
    final targetTable = 'public.${rule.target.tableName}';
    String ancestors(String start, String sought) =>
        '''
exists (
    with recursive up(id) as (
      select row.${parent!.columnName} from $targetTable row where row.id = new.$start
      union
      select row.${parent.columnName} from $targetTable row join up on row.id = up.id
    )
    select 1 from up where up.id = new.$sought
  )''';
    final hierarchy = parent == null
        ? ''
        : '''
  if ${ancestors(from, to)} or ${ancestors(to, from)} then
    raise exception ${_quote(rule.spec.hierarchyMessage!)} using errcode = '23514';
  end if;
''';
    final cycle = _quote(rule.spec.cycleMessage);
    final trigger = '${rule.link.tableName}_acyclic';
    final reachesFrom = !rule.spec.throughHierarchy
        ? '''
exists (
    with recursive reach(id) as (
      select link.$to from ${rule.table} link
      where link.$from = new.$to and link.$active and link.id <> new.id$live
      union
      select link.$to from ${rule.table} link join reach on link.$from = reach.id
      where link.$active and link.id <> new.id$live
    )
    select 1 from reach where reach.id = new.$from
  )'''
        : _reachesThroughHierarchy(
            rule,
            start: 'new.$to',
            sought: 'new.$from',
            skipLink: ' and link.id <> new.id',
          );
    final topCycle = switch (rule.spec.topCycleMessage) {
      null => '',
      final message =>
        '''
  if ${_reachesThroughTops(rule, seed: 'select row.id, row.${parent!.columnName} from $targetTable row where row.id = new.$to${_liveRow(rule)}', sought: 'new.$from', skipLink: ' and link.id <> new.id')} then
    raise exception ${_quote(message)} using errcode = '23514';
  end if;
''',
    };
    buffer.writeln('''
create or replace function ${rule.function}()
returns trigger
language plpgsql
security definer
set search_path = ''
as \$\$
begin
  if not new.$active${rule.link.hasSoftDeletableCapability ? ' or new.deleted_at is not null' : ''} then
    return new;
  end if;
$hierarchy  if $reachesFrom then
    raise exception $cycle using errcode = '23514';
  end if;
$topCycle  return new;
end;
\$\$;

revoke all on function ${rule.function}() from public, anon, authenticated, service_role;
drop trigger if exists $trigger on ${rule.table};
create trigger $trigger before insert or update of $active, $from, $to on ${rule.table} for each row execute function ${rule.function}();
''');
    if (rule.spec.topCycleMessage case final message?) {
      // Moving a row changes the top its links land on: the top it now
      // sits under must not lead back to itself.
      final parentColumn = parent!.columnName;
      final move = '${rule.function}_top_move';
      final moveTrigger = '${rule.link.tableName}_acyclic_top_move';
      final live = _liveRow(rule);
      final reachesTop = _reachesThroughTops(
        rule,
        before:
            '''
up(id, parent) as (
      select row.id, row.$parentColumn from $targetTable row where row.id = new.id
      union
      select row.id, row.$parentColumn from $targetTable row join up on row.id = up.parent
      where true$live
    ),
    top(id) as (select up.id from up where up.parent is null),
    ''',
        seed:
            'select row.id, row.$parentColumn from ${rule.table} link '
            'join $targetTable row on row.id = link.$to '
            'where link.$from = (select top.id from top) and link.$active'
            '${_liveLink(rule)}$live',
        sought: '(select top.id from top)',
      );
      buffer.writeln('''
create or replace function $move()
returns trigger
language plpgsql
security definer
set search_path = ''
as \$\$
begin
  if new.$parentColumn is not distinct from old.$parentColumn then
    return new;
  end if;
  if $reachesTop then
    raise exception ${_quote(message)} using errcode = '23514';
  end if;
  return new;
end;
\$\$;

revoke all on function $move() from public, anon, authenticated, service_role;
drop trigger if exists $moveTrigger on $targetTable;
create trigger $moveTrigger after update of $parentColumn on $targetTable for each row execute function $move();
''');
    }
    if (parent == null || !rule.spec.throughHierarchy) continue;
    // Moving a row under another closes a cycle when the row already leads
    // to its new parent through links and the rows under it.
    final parentColumn = parent.columnName;
    final move = '${rule.function}_move';
    final moveTrigger = '${rule.link.tableName}_acyclic_move';
    final reachesParent = _reachesThroughHierarchy(
      rule,
      start: 'new.id',
      sought: 'new.$parentColumn',
    );
    buffer.writeln('''
create or replace function $move()
returns trigger
language plpgsql
security definer
set search_path = ''
as \$\$
begin
  if new.$parentColumn is null or new.$parentColumn is not distinct from old.$parentColumn then
    return new;
  end if;
  if $reachesParent then
    raise exception $cycle using errcode = '23514';
  end if;
  return new;
end;
\$\$;

revoke all on function $move() from public, anon, authenticated, service_role;
drop trigger if exists $moveTrigger on $targetTable;
create trigger $moveTrigger before update of $parentColumn on $targetTable for each row execute function $move();
''');
  }
  return buffer.toString();
}

/// Whether following active links and the rows sitting under one another
/// from [start] reaches [sought]; [skipLink] leaves out the link a trigger
/// is writing.
String _reachesThroughHierarchy(
  ResolvedAcyclic rule, {
  required String start,
  required String sought,
  String skipLink = '',
}) {
  final from = rule.from.columnName;
  final to = rule.to.columnName;
  final active = rule.active.columnName;
  final parent = rule.parent!.columnName;
  final liveLink = rule.link.hasSoftDeletableCapability
      ? ' and link.deleted_at is null'
      : '';
  final liveRow = rule.target.hasSoftDeletableCapability
      ? ' and row.deleted_at is null'
      : '';
  return '''
exists (
    with recursive reach(id) as (
      select $start
      union
      select step.id from reach cross join lateral (
        select link.$to as id from ${rule.table} link
        where link.$from = reach.id and link.$active$skipLink$liveLink
        union all
        select row.id from public.${rule.target.tableName} row
        where row.$parent = reach.id$liveRow
      ) step
    )
    select 1 from reach where reach.id = $sought
  )''';
}

/// Whether climbing from the rows of [seed], an `(id, parent)` select, to
/// the row at the top of each and following only the active links of rows
/// at the top reaches [sought] at the top itself; [before] adds common table
/// expressions ahead of the walk, and [skipLink] leaves out the link a
/// trigger is writing.
String _reachesThroughTops(
  ResolvedAcyclic rule, {
  required String seed,
  required String sought,
  String before = '',
  String skipLink = '',
}) {
  final from = rule.from.columnName;
  final to = rule.to.columnName;
  final active = rule.active.columnName;
  final parent = rule.parent!.columnName;
  final target = 'public.${rule.target.tableName}';
  final liveRow = _liveRow(rule);
  return '''
exists (
    with recursive ${before}reach(id, parent) as (
      $seed
      union
      select step.id, step.parent from reach cross join lateral (
        select row.id, row.$parent as parent from $target row
        where row.id = reach.parent$liveRow
        union all
        select row.id, row.$parent from ${rule.table} link
        join $target row on row.id = link.$to
        where reach.parent is null and link.$from = reach.id
          and link.$active$skipLink${_liveLink(rule)}$liveRow
      ) step
    )
    select 1 from reach where reach.id = $sought and reach.parent is null
  )''';
}

String _liveRow(ResolvedAcyclic rule) =>
    rule.target.hasSoftDeletableCapability ? ' and row.deleted_at is null' : '';

String _liveLink(ResolvedAcyclic rule) =>
    rule.link.hasSoftDeletableCapability ? ' and link.deleted_at is null' : '';

String _quote(String value) => "'${value.replaceAll("'", "''")}'";
