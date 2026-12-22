import 'dart:io';

import 'package:build/build.dart';
import 'package:build_test/build_test.dart';
import 'package:nodus/builder.dart';
import 'package:test/test.dart';

import 'support/change_recipients.dart';
import 'support/test_package_config.dart';

void main() {
  initializeBuildTestEnvironment();

  test('Entity safely defaults to unbounded cardinality', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity()
abstract class Note implements OwnedBy<Note, Account> {}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains(
              'Cardinality get cardinality => '
              'Cardinality.unbounded',
            ),
            contains('LocalEntityQueryCache.database'),
            isNot(contains('ReadOnlyObservableList<Note> get all')),
          ]),
        ),
      },
    );
  });

  test('rejects an entity without a nominal ownership contract', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity()
abstract class Note {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('@Entity classes must implement OwnedBy<Self, Owner>'),
    );
  });

  test('convergent creates derive their identity from a unique key', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

enum Placement { auto, added }

@Entity(
  convergentCreates: true,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
  ],
  indexes: [
    CompoundIndex([#ownerId, #day], unique: true),
  ],
)
abstract class DayPlan implements OwnedBy<DayPlan, Account> {
  abstract final LocalDate day;

  @Persisted(
    defaultValue: Placement.added,
    conflict: ConflictStrategy.localWins,
    yieldingValues: [Placement.auto],
  )
  abstract final Placement placement;
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('ConvergentCreateDescriptor'),
            contains("yieldingValues: const ['auto'],"),
          ]),
        ),
      },
    );
  });

  test(
    'a rebased action moves its queued values through the declared rebase',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

typedef Level = ({int level});

@Entity(
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
  ],
)
abstract class Gauge implements OwnedBy<Gauge, Account> {
  @Persisted(defaultValue: 0)
  abstract final int level;

  @Action(rebase: Gauge.rebaseRaise)
  Future<void> raise({required int level});

  static Level rebaseRaise(Level madeOn, Level now, Level raised) =>
      (level: now.level + raised.level - madeOn.level);
}

final class Account {}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/note.entity.g.dart': decodedMatches(
            allOf([
              contains('RebasedActionsDescriptor'),
              contains('JsonMap _rebaseGaugeRaise('),
              contains('final rebased = Gauge.rebaseRaise('),
              contains("fieldNames: const ['level'],"),
              contains('rebase: _rebaseGaugeRaise,'),
            ]),
          ),
        },
      );
    },
  );

  test('rejects a rebase that does not take the action\'s values', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
  ],
)
abstract class Gauge implements OwnedBy<Gauge, Account> {
  @Persisted(defaultValue: 0)
  abstract final int level;

  @Action(rebase: Gauge.rebaseRaise)
  Future<void> raise({required int level});

  static int rebaseRaise(int madeOn, int now, int raised) => now;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('The rebase of entity action `raise` must be a static method'),
    );
  });

  test('rejects convergent creates without a unique key', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  convergentCreates: true,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
  ],
)
abstract class DayPlan implements OwnedBy<DayPlan, Account> {
  abstract final LocalDate day;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains(
        'Entity.convergentCreates requires an unconditional unique key that '
        'the identity is derived from.',
      ),
    );
  });

  test('rejects yielding values that leave nothing to win', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

enum Placement { auto, added }

@Entity()
abstract class DayPlan implements OwnedBy<DayPlan, Account> {
  @Persisted(
    defaultValue: Placement.added,
    yieldingValues: [Placement.auto, Placement.added],
  )
  abstract final Placement placement;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains(
        'Persisted yieldingValues must leave at least one value that does not '
        'yield',
      ),
    );
  });

  test('recognizes transitive ownership and lifecycle capabilities', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

abstract interface class AccountOwned<Self>
    implements OwnedBy<Self, Account> {}

abstract interface class Removable implements SoftDeletable {}

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements AccountOwned<Note>, Removable {}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('final LocalId<Note> id'),
            contains('LocalId<Account> get ownerId'),
            contains('Future<void> remove()'),
            contains('Future<void> restore()'),
          ]),
        ),
      },
    );
  });

  test('graph target infers one replicated binding per entity', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity()
abstract class Note implements OwnedBy<Note, Account> {}

final class Account {}
''';
    final sources = _sources(source);

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains(
              "typeIdentity: 'package:nodus/nodus.g.dart#TestGraphSyncTarget'",
            ),
            contains("wireName: 'supabase'"),
            contains('entityType: \'Note\''),
            contains('mode: SyncMode.replicated'),
            contains('target: supabaseSyncTarget'),
            contains(
              'static final supabaseSyncDefinition = '
              'definition.syncSubgraphFor(',
            ),
            contains('required TestGraphSyncAdapters syncAdapters'),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
      },
    );
  });

  group('member operations', () {
    const day = r'''
import 'package:nodus/nodus.dart';

import 'slot.dart';

const _pinned = Compare.isIn(MemberField(#lane), [Lane.pinned]);

@MemberOperations(#slots, [
  MemberOperation(
    #pinSlot,
    description: 'Pins a slot after the pinned ones.',
    steps: [
      When(_pinned, [Stop()]),
      EnsureMember(),
      Act(#pin),
      Place.afterLast(_pinned),
    ],
  ),
])
@Entity(
  convergentCreates: true,
  identity: DerivedIdentity('3d7c2f0e-5b8a-4e61-9a0d-6c1f2b7e9a45', [
    #ownerId,
    #day,
  ]),
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
  ],
  indexes: [
    CompoundIndex([#ownerId, #day], unique: true),
  ],
)
abstract class Day implements OwnedBy<Day, Account> {
  abstract final LocalDate day;
}

final class Account {}
''';
    const slot = r'''
import 'package:nodus/nodus.dart';

import 'note.dart';

enum Lane { open, pinned }

@Entity(
  convergentCreates: true,
  identity: DerivedIdentity('8b1e4c27-6d3f-4a90-b2c5-1e7f9d0a3c68', [
    #dayId,
    #label,
  ]),
  cardinality: Cardinality.bounded,
  orderScope: [#dayId],
  indexes: [
    CompoundIndex([#dayId, #label], unique: true),
  ],
)
abstract class Slot implements OwnedBy<Slot, Account>, SoftDeletable, Ordered {
  @OwnerReference()
  @AccessReference()
  @Reference(
    inverse: 'slots',
    onDelete: ReferenceDeleteAction.cascade,
    aggregateMember: true,
  )
  abstract final LocalId<Day> dayId;

  abstract final String label;

  @Persisted(defaultValue: Lane.open, editable: false)
  abstract final Lane lane;

  @Action(values: [ActionValue(#lane, Lane.pinned)])
  Future<void> pin();
}
''';
    Map<String, String> sources({String action = '#pin'}) => {
      ..._sources(day.replaceFirst('Act(#pin)', 'Act($action)')),
      'nodus|lib/slot.dart': slot,
    };

    test('generate one rule for the application and the database', () async {
      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources(),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains(
                'LocalId<Day> dayIdFor(LocalId<Account> ownerId, '
                'LocalDate day)',
              ),
              contains("'\${ownerId.value}/\${day.value}'"),
              contains(
                'LocalId<Slot> slotIdFor(LocalId<Day> dayId, '
                'String label)',
              ),
              contains('extension DayMemberOperations on Day {'),
              contains('/// Pins a slot after the pinned ones.'),
              contains('Future<void> pinSlot('),
              contains('await entityGraph.transaction(() async {'),
              contains('member = await slots(entityGraph)'),
              contains('.create(id: slotIdFor(id, label), label: label);'),
              contains('await member!.pin();'),
              contains(
                'await entityGraph.slots.moveAfter(member!.id, '
                'anchors.last.id);',
              ),
            ]),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains('create or replace function public.nodus_uuid_v5('),
              contains(
                'create or replace function public.days_id_for('
                'p_owner_id uuid, p_day date)',
              ),
              contains('create or replace function public.days_pin_slot('),
              contains(
                "      if uuid_extract_version((current_operation ->> 'entityId')::uuid) = 5\n"
                "          and (current_operation ->> 'entityId')::uuid is distinct from "
                "public.days_id_for((current_operation -> 'patch' -> 'ownerId' #>> '{}')::uuid, "
                "(current_operation -> 'patch' -> 'day' #>> '{}')::date) then\n"
                "        raise exception 'Create identity does not derive from its key' "
                "using errcode = '22023';",
              ),
              contains(
                "public.slots_id_for((current_operation -> 'patch' -> 'dayId' #>> '{}')::uuid, "
                "current_operation -> 'patch' -> 'label' #>> '{}') then",
              ),
              contains(
                'begin\n'
                '  if public.is_agent_request() then\n'
                "    raise exception 'Agents cannot run this operation' "
                "using errcode = '42501';",
              ),
              contains("'operation', 'create',"),
              contains("'commandName', 'moveInOrder',"),
              contains("member.lane in ('pinned')"),
              contains(
                'grant execute on function '
                'public.days_pin_slot(uuid, jsonb) to authenticated;',
              ),
            ]),
          ),
        },
      );
    });

    test('reject an action the member does not declare', () async {
      final result = await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources(action: '#unpin'),
        rootPackage: 'nodus',
      );

      expect(result.succeeded, isFalse);
      expect(
        result.errors.join('\n'),
        contains('`unpin` is not a declared action of Slot.'),
      );
    });
  });

  group('check-ins', () {
    const types = r'''
import 'dart:collection';

import 'package:nodus/nodus.dart';

@DayParts({Part.morning: 0, Part.evening: 17}, wholeDay: Part.allDay)
enum Part { morning, evening, allDay }

@ScalarFlags(['morning', 'evening', 'all_day'])
final class Parts extends IterableBase<Part>
    implements PersistedScalarValue<int> {
  const Parts.fromScalar(this._scalar);

  final int _scalar;

  @override
  int toScalar() => _scalar;

  @override
  Iterator<Part> get iterator =>
      Part.values.where((part) => _scalar & (1 << part.index) != 0).iterator;
}

sealed class Rhythm {
  const Rhythm();
}

final class DailyRhythm extends Rhythm {
  const DailyRhythm();
}

final class HourlyRhythm extends Rhythm {
  const HourlyRhythm(this.everyHours);

  @Persisted(minValue: 1)
  final int everyHours;
}
''';
    const account = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded, ownership: Ownership.identity)
abstract class Account implements OwnedBy<Account, Account> {
  @Persisted(defaultValue: 'UTC')
  abstract final String timezone;
}
''';
    const plant = r'''
import 'package:nodus/nodus.dart';

import 'account.dart';
import 'types.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Plant implements OwnedBy<Plant, Account>, SoftDeletable {
  @Persisted(defaultValue: 4)
  abstract final Parts parts;

  @PersistedVariant()
  abstract final Rhythm rhythm;

  @Persisted(defaultValue: false)
  abstract final bool isSilk;
}
''';
    const unwatering = r'''
import 'package:nodus/nodus.dart';

import 'account.dart';
import 'plant.dart';
import 'types.dart';

@Entity()
abstract class Unwatering implements OwnedBy<Unwatering, Account> {
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Plant> plantId;

  abstract final LocalDate wateredOn;

  abstract final Part part;

  abstract final String? reason;
}
''';
    const source = r'''
import 'package:nodus/nodus.dart';

import 'account.dart';
import 'plant.dart';
import 'types.dart';
import 'unwatering.dart';

@AgentAccess()
@CheckIns(
  subject: #plantId,
  date: #wateredOn,
  part: #part,
  at: #wateredAt,
  timezone: #timezone,
  scheduledParts: #parts,
  intervals: [Every.hours(#everyHours)],
  refusals: [Refusal(#isSilk, 'A silk plant needs no water.')],
  details: [#litres],
  undoneAs: UndoneAs(Unwatering, comment: #reason),
  checkInTool: 'water_plant',
  undoTool: 'unwater_plant',
)
@Entity()
abstract class Watering implements OwnedBy<Watering, Account>, SoftDeletable {
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Plant> plantId;

  @Persisted(editable: false)
  abstract final LocalDate wateredOn;

  abstract final DateTime wateredAt;

  @Persisted(defaultValue: Part.allDay, editable: false)
  abstract final Part part;

  abstract final int? litres;
}
''';
    Map<String, String> sources({String partTypes = types}) => {
      ..._sources(source),
      'nodus|lib/types.dart': partTypes,
      'nodus|lib/account.dart': account,
      'nodus|lib/plant.dart': plant,
      'nodus|lib/unwatering.dart': unwatering,
    };

    test(
      'generate the same rules for the application and the database',
      () async {
        await testBuilder(
          inferredEntityGraphBuilder(BuilderOptions.empty),
          sources(),
          rootPackage: 'nodus',
          outputs: {
            'nodus|lib/nodus.g.dart': decodedMatches(anything),
            'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
              anything,
            ),
            'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
            'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
              allOf([
                contains('Part partAt(DateTime moment) {'),
                contains('if (hour >= 17) return Part.evening;'),
                contains('extension PlantCheckIns on Plant {'),
                contains('Future<Watering> checkIn('),
                contains('int? litres,'),
                contains(
                  'FutureOr<void> Function(WateringMutationDraft draft)? fill,',
                ),
                contains('if (this.isSilk) {'),
                contains("message: 'A silk plant needs no water.',"),
                contains('final wholeDay = this.parts.contains(Part.allDay);'),
                contains('HourlyRhythm(:final everyHours) =>'),
                contains('if (local.isBefore(due)) {'),
                contains('tombstones: TombstoneVisibility.include,'),
                contains('Future<List<Watering>> undoCheckIn('),
                contains('await entityGraph.unwaterings.create('),
                contains('Future<bool> owesCheckInOn('),
                contains('Future<List<Watering>> logDay('),
                contains('reason: reason,'),
              ]),
            ),
            'nodus|supabase/nodus/schema.sql': decodedMatches(
              allOf([
                contains(
                  'create or replace function public.part_at('
                  'p_moment timestamptz, p_timezone text)',
                ),
                contains("when hour >= 17 then 'evening'"),
                contains(
                  'create or replace function public.waterings_check_in(',
                ),
                contains("raise exception 'A silk plant needs no water.'"),
                contains('whole_day := (subject.parts & 4) <> 0;'),
                contains(
                  'interval_active := (subject.every_hours is not null);',
                ),
                contains('make_interval(hours => subject.every_hours::int)'),
                contains(
                  'create or replace function public.waterings_undo_check_in(',
                ),
                contains('perform public.push_unwaterings_operations('),
                contains(
                  'create or replace function public.waterings_owes_check_in(',
                ),
                contains(
                  'create or replace function public.waterings_log_day(',
                ),
                contains(
                  'create or replace function public.agent_tool_water_plant(',
                ),
                contains('"name": "unwater_plant"'),
              ]),
            ),
          },
        );
      },
    );

    test('reject a part enum without day parts', () async {
      final result = await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources(
          partTypes: types.replaceFirst(
            '@DayParts({Part.morning: 0, Part.evening: 17}, '
                'wholeDay: Part.allDay)\n',
            '',
          ),
        ),
        rootPackage: 'nodus',
      );

      expect(result.succeeded, isFalse);
      expect(
        result.errors.join('\n'),
        contains('must be an enum annotated with DayParts'),
      );
    });
  });

  test('localOnly explicitly ignores a graph default target', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(sync: SyncMode.localOnly)
abstract class Note implements OwnedBy<Note, Account> {}

final class Account {}
''';
    final sources = _sources(source);

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('mode: SyncMode.localOnly'),
            isNot(contains('target: supabaseSyncTarget')),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
      },
    );
  });

  test('imported sync generates one minimal inbound adapter slot', () async {
    final sources = _sources(
      r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  sync: SyncMode.imported,
  grants: [RlsGrant(RlsOperation.select, RlsPrincipal.owner)],
)
abstract class ImportedNote implements OwnedBy<ImportedNote, Account> {}
''',
      fileName: 'imported_note.dart',
    )..['nodus|lib/account.dart'] = 'final class Account {}';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('final PullSyncAdapter supabase;'),
            isNot(contains('final PushSyncAdapter supabase;')),
            isNot(contains('final PushPullSyncAdapter')),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([contains('create table if not exists public.imported_notes')]),
        ),
      },
    );
  });

  test(
    'Supabase pull exposes only inbound entities on the same target',
    () async {
      final sources =
          _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  sync: SyncMode.imported,
  grants: [RlsGrant(RlsOperation.select, RlsPrincipal.owner)],
)
abstract class ImportedNote implements OwnedBy<ImportedNote, Account> {}
''', fileName: 'imported_note.dart')
            ..['nodus|lib/account.dart'] = 'final class Account {}'
            ..['nodus|lib/exported_note.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  sync: SyncMode.exported,
)
abstract class ExportedNote implements OwnedBy<ExportedNote, Account> {}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains('create table if not exists public.imported_notes'),
              contains('create table if not exists public.exported_notes'),
              contains("when 'ImportedNote' then"),
              isNot(contains("when 'ExportedNote' then")),
            ]),
          ),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
        },
      );
    },
  );

  test('rejects an ad hoc sync-target enum outside nodus.lock', () async {
    const noteSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/sync_targets.dart';

@Entity(syncTarget: SecondaryTarget.convex)
abstract class Note implements OwnedBy<Note, Account> {}

final class Account {}
''';
    final sources = _sources(noteSource)
      ..['nodus|lib/sync_targets.dart'] = 'enum SecondaryTarget { convex }';

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('must use exactly one sync-target enum type'),
    );
  });

  test('rejects local mutation surfaces on imported projections', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  sync: SyncMode.imported,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
  ],
)
abstract class Note implements OwnedBy<Note, Account> {
  abstract final String title;
}

final class Account {}
''';
    final sources = _sources(source);

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('is imported and must be a read-only projection'),
    );
  });

  test('generates atomic typed domain actions for read-only fields', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

enum GoalStatus { active, completed }

@Entity(cardinality: Cardinality.bounded)
abstract class Goal implements OwnedBy<Goal, Account> {
  @Persisted(
    defaultValue: GoalStatus.active,
    transitions: [
      AllowedTransition(GoalStatus.active, GoalStatus.completed),
      AllowedTransition(GoalStatus.completed, GoalStatus.active),
    ],
  )
  abstract final GoalStatus status;

  abstract final DateTime? completedAt;
  abstract final DateTime? reviewedAt;
  abstract final String title;
  abstract final String? description;
  @Persisted(defaultValue: 0)
  abstract final int priority;
  abstract final DateTime updatedAt;

  @Action(values: [
    ActionValue(#status, GoalStatus.completed),
    ActionValue.clockNow(#completedAt),
  ])
  Future<void> complete();

  @Action(values: [
    ActionValue(#status, GoalStatus.active),
    ActionValue.clear(#completedAt),
  ])
  Future<void> reopen();

  @Action()
  Future<void> recordReview({required DateTime reviewedAt});
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'goal.dart'),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/goal.entity.g.dart': decodedMatches(
          allOf([
            contains('Future<void> complete()'),
            contains('Future<void> reopen()'),
            isNot(contains('Future<void> edit({')),
            contains(
              'Future<void> recordReview({required DateTime reviewedAt})',
            ),
            contains(
              'return _generatedMutationCompletion(_generatedLocalCommit);',
            ),
            contains('ActionPolicyProvider'),
            contains('ActionPolicy get actionPolicy'),
            contains("fixedInitialValues: {'completedAt': null}"),
            isNot(contains("'description': null")),
            isNot(contains("'priority': 0")),
            contains('firstWriteOnly: true'),
            contains('final nextStatus = GoalStatus.completed;'),
            contains(
              'final nextCompletedAt = oldCompletedAt ?? _generatedActionTime;',
            ),
            contains('final syncPatch = GoalFields.status'),
            contains('.patch(nextStatus)'),
            contains('.merge(GoalFields.completedAt.patch(nextCompletedAt))'),
            contains('statusChanged &&'),
            contains('patch: syncPatch.merge(GoalFields.updatedAt.patch('),
            contains('mutable: true'),
            contains('LocalId<Goal> allocateId() => _engine.allocateId();'),
            contains(
              'Future<Goal> create({\n    LocalId<Goal>? id,\n    DateTime? reviewedAt,\n    required String title,\n    String? description,\n    int priority = 0,',
            ),
            contains("'ownerId': GoalFields.ownerId.encode(_ownerId),"),
            contains('principals: const [RlsPrincipal.owner],'),
            contains('id: id,'),
            contains("'completedAt': GoalFields.completedAt.encode(null)"),
            isNot(contains('set status(')),
            isNot(contains('set completedAt(')),
            contains('final class GoalMutationDraft'),
            contains('final EntityDraftField<String> _titleField;'),
            contains('set title(String value)'),
            contains('final EntityDraftField<String?> _descriptionField;'),
            contains('final EntityDraftField<int> _priorityField;'),
            contains('final EntityDraftField<DateTime?> _reviewedAtField;'),
          ]),
        ),
      },
    );
  });

  test(
    'generates explicit paged query actions and lifecycle operations',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity()
abstract class Notification
    implements OwnedBy<Notification, Account>, SoftDeletable {
  @Persisted(defaultValue: false)
  abstract final bool read;

  @Action(
    values: [ActionValue(#read, true)],
    bulk: true,
  )
  Future<void> markRead();
}

final class Account {}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        _sources(source, fileName: 'notification.dart'),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            contains('"bulk": true'),
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains('final TestGraphEntityGraph _entityGraph;'),
              contains('Future<EntityBulkMutationResult> removeAll()'),
              contains('Future<EntityBulkMutationResult> restoreAll()'),
              contains('Future<EntityBulkMutationResult> markReadAll()'),
              contains('runTransaction: _entityGraph.transaction'),
            ]),
          ),
        },
      );
    },
  );

  test(
    'generates paged lifecycle operations for a declared self hierarchy',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
    RlsGrant(RlsOperation.delete, RlsPrincipal.owner),
  ],
)
abstract class Task
    implements OwnedBy<Task, Account>, SoftDeletable, Archivable {
  @Reference(
    inverse: 'children',
    onDelete: ReferenceDeleteAction.cascade,
    hierarchy: true,
  )
  abstract final LocalId<Task>? parentTaskId;
}

final class Account {}
''';

      final sources = _sources(source, fileName: 'task.dart');
      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/task.entity.g.dart': decodedMatches(
            allOf([
              contains('Future<EntityBulkMutationResult> removeHierarchy('),
              contains('if (entity.ownerId != _ownerId) return false;'),
              contains('Future<EntityBulkMutationResult> restoreHierarchy('),
              contains(
                'Future<EntityBulkMutationResult> setHierarchyArchived(',
              ),
              contains("parentFieldName: 'parentTaskId'"),
              contains('requireActiveExternalParent: true'),
              contains('childrenFirst: archived'),
            ]),
          ),
        },
      );
      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            contains('"hierarchy": true'),
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
        },
      );
    },
  );

  test(
    'does not infer soft-delete bulk actions from internal tombstones',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity()
abstract class Selection
    implements OwnedBy<Selection, Account>, Activatable {}

final class Account {}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        _sources(source, fileName: 'selection.dart'),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains('final class SelectionList'),
              isNot(contains('Future<EntityBulkMutationResult> removeAll()')),
              isNot(contains('Future<EntityBulkMutationResult> restoreAll()')),
            ]),
          ),
        },
      );
    },
  );

  test(
    'generates named durable process and secondary projection lanes',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity()
abstract class Notification implements OwnedBy<Notification, Account> {
  abstract final String status;
  abstract final String message;
}

@EntityProcess(
  name: 'applyOutcomes',
  source: WorkSource(Notification, fields: [#status]),
)
abstract final class ApplyOutcomesProcess {}

@SecondaryProjection(
  name: 'homeWidgets',
  sources: [WorkSource(Notification, fields: [#status, #message])],
)
abstract final class HomeWidgetsProjection {}

final class Account {}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        _sources(source, fileName: 'notification.dart'),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            allOf([
              contains('"name": "applyOutcomes"'),
              contains('"kind": "process"'),
              contains('"name": "homeWidgets"'),
              contains('"kind": "projection"'),
            ]),
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains('void installApplyOutcomesProcess({'),
              contains('EntityPredicate<Notification> Function()? scope'),
              contains('where: scope?.call()'),
              contains('void installHomeWidgetsProjection({'),
              contains('Future<void> runHomeWidgetsProjectionNow()'),
              contains("import 'package:flutter/widgets.dart' hide Table;"),
              contains('final class TestGraphEntityGraphScope'),
              contains('extension TestGraphEntityGraphBuildContext'),
              contains('withReadyTestGraphEntityGraph<R>'),
              contains('testGraphEntityGraphSession.withReadyGraph(action)'),
              contains("name: 'applyOutcomes'"),
              contains('GeneratedDurableWorkKind.process'),
              contains('GeneratedDurableWorkKind.projection'),
              contains("change.affectsFields(const {'status'})"),
              contains("change.affectsFields(const {'status', 'message'})"),
            ]),
          ),
        },
      );
    },
  );

  test('rejects a process that wakes on its own source again', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity()
abstract class Notification implements OwnedBy<Notification, Account> {
  abstract final String status;
}

@EntityProcess(
  name: 'applyOutcomes',
  source: WorkSource(Notification, fields: [#status]),
  wakeOn: [WorkSource(Notification)],
)
abstract final class ApplyOutcomesProcess {}

final class Account {}
''';

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'notification.dart'),
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Durable work `applyOutcomes` repeats source `Notification`.'),
    );
  });

  test(
    'infers ordinary drafts and keeps explicit creation facts read-only',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  abstract final String title;

  @Persisted(editable: false)
  abstract final String importedSource;
}

final class Account {}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/note.entity.g.dart': decodedMatches(
            allOf([
              contains('NoteMutationDraft beginEdit()'),
              contains('NoteMutationDraft beginCreate({LocalId<Note>? id})'),
              contains('LocalId<Note> get id => _entity?.id ?? _createId!'),
              contains('id: _createId'),
              contains('final String? _baseTitle;'),
              isNot(contains('_baseImportedSource')),
              contains('entity.importedSource,'),
              contains('writable: false'),
              contains("name: 'importedSource'"),
              contains('mutable: false'),
            ]),
          ),
        },
      );
    },
  );

  test('rejects draft editability on fixed-action fields', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  @Persisted(editable: true)
  abstract final String title;

  @Action(values: [ActionValue(#title, 'Untitled')])
  Future<void> resetTitle();
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('`title` cannot be draft-editable'),
    );
  });

  test('keeps ordinary action parameters draft-editable while guarding the '
      'exclusive action shape', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  abstract final String title;

  @Persisted(editable: false)
  abstract final DateTime? reviewedAt;

  @Action(values: [ActionValue.clockNow(#reviewedAt)])
  Future<void> recordReview({required String title});
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('NoteMutationDraft beginEdit()'),
            contains('final EntityDraftField<String> _titleField;'),
            isNot(contains('_baseReviewedAt')),
            contains("fieldNames: const ['title', 'reviewedAt']"),
            contains("guardedFieldNames: const ['reviewedAt']"),
          ]),
        ),
      },
    );

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains("p_patch ? 'reviewedAt'"),
            isNot(contains("p_patch ? 'title'\n     and not")),
            contains("p_patch ?& array['title', 'reviewedAt']::text[]"),
          ]),
        ),
      },
    );
  });

  test('action targets use ordinary typed patches in generated SQL', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

enum GoalStatus { active, completed }

@Entity(cardinality: Cardinality.bounded)
abstract class Goal implements OwnedBy<Goal, Account> {
  @Persisted(
    defaultValue: GoalStatus.active,
    transitions: [
      AllowedTransition(GoalStatus.active, GoalStatus.completed),
    ],
  )
  abstract final GoalStatus status;
  abstract final DateTime? completedAt;

  @Action(values: [
    ActionValue(#status, GoalStatus.completed),
    ActionValue.clockNow(#completedAt),
  ])
  Future<void> complete();
}

final class Account {}
''';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'goal.dart'),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains(
              "status = case when p_operation = 'patch' and p_patch ? 'status'",
            ),
            contains(
              "completed_at = case when p_operation = 'patch' and p_patch ? 'completedAt'",
            ),
            contains("current_row.status = 'active'"),
            contains("(p_patch -> 'status' #>> '{}') = 'completed'"),
            contains("p_patch ?& array['status', 'completedAt']::text[]"),
            contains('current_row.completed_at is null'),
            contains('Invalid initial entity action state'),
            contains("Patch does not match a declared entity action"),
            // A patch made on an older version conflicts before it is
            // judged, so a first-write-only time set meanwhile yields on
            // the client's rebase instead of refusing the patch.
            contains(
              "raise exception 'Version conflict' using errcode = 'PT409';\n"
              '  end if;\n'
              "  if p_operation = 'patch' and p_patch ? 'completedAt'\n"
              '     and not (',
            ),
            isNot(contains('complete_goal')),
          ]),
        ),
      },
    );
  });

  test('an actor action records the signed-in account, which the database '
      'checks and fills in for older apps', () async {
    const account = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded, ownership: Ownership.identity)
abstract class Account implements OwnedBy<Account, Account> {
  @Persisted(defaultValue: 'UTC')
  abstract final String timezone;
}
''';
    const source = r'''
import 'package:nodus/nodus.dart';

import 'account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Chore implements OwnedBy<Chore, Account> {
  abstract final DateTime? startedAt;

  @Persisted(sinceProtocolVersion: 2)
  @Reference(onDelete: ReferenceDeleteAction.setNull)
  abstract final LocalId<Account>? startedById;

  @Action(values: [
    ActionValue.clockNow(#startedAt),
    ActionValue.actor(#startedById),
  ])
  Future<void> start();

  @Action(values: [
    ActionValue.clear(#startedAt),
    ActionValue.clear(#startedById),
  ])
  Future<void> pause();
}
''';

    final sources = {
      ..._sources(source, fileName: 'chore.dart'),
      'nodus|lib/account.dart': account,
    };

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/account.entity.g.dart': decodedMatches(anything),
        'nodus|lib/chore.entity.g.dart': decodedMatches(
          allOf([
            contains(
              "ActionAssignment.actor('startedById', firstWriteOnly: true)",
            ),
            // It keeps who already runs it, else takes the signed-in account.
            contains(
              'oldStartedById ??\n'
              '        (switch (_mutationSink.authenticatedPrincipalId) {\n'
              '          final id? => LocalId<Account>(id),',
            ),
          ]),
        ),
      },
    );

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            // A client may name only itself, or keep who already runs it.
            contains(
              "(current_row.started_by_id is null and "
              "((p_patch -> 'startedById' #>> '{}')::uuid) = auth.uid())",
            ),
            // An older app's start and pause still take their shape.
            contains(
              'create or replace function public.upcast_chores_operation('
              'p_operation jsonb)\n'
              'returns jsonb\n'
              'language plpgsql\n'
              'stable',
            ),
            contains(
              "jsonb_set(p_operation, '{patch,startedById}', "
              'to_jsonb(auth.uid()), true)',
            ),
            contains(
              "jsonb_set(p_operation, '{patch,startedById}', "
              "'null'::jsonb, true)",
            ),
          ]),
        ),
      },
    );
  });

  test('rejects unsafe or ambiguous entity actions', () async {
    final cases = <(String, String)>[
      (
        'String title = "";\n  @Action()\n  Future<void> rename({required String title});',
        'Persisted entity field `title` must be declared final',
      ),
      (
        'abstract final String title;\n  @Action()\n  Future<void> rename({String title = ""});',
        'parameters must be required',
      ),
      (
        'abstract final String title;\n  @Action()\n  Future<void> rename({required int title});',
        'must match persisted field type',
      ),
      (
        'abstract final String title;\n  @Action()\n  Future<void> refresh();',
        'must mutate at least one field',
      ),
      (
        'abstract final String title;\n  @Action(values: [ActionValue.clockNow(#title)])\n  Future<void> stamp();',
        'clockNow requires a DateTime field',
      ),
      (
        'abstract final String title;\n  @Action(values: [ActionValue.clear(#title)])\n  Future<void> clearTitle();',
        'clear requires a nullable field',
      ),
      (
        'abstract final String? title;\n  @Action(values: [ActionValue.actor(#title)])\n  Future<void> claim();',
        'actor requires a reference to an identity-owned entity',
      ),
      (
        '@Persisted(defaultValue: GoalStatus.active)\n  abstract final GoalStatus status;\n  @Action(values: [ActionValue(#status, OtherStatus.completed)])\n  Future<void> complete();',
        'must use its enum type `GoalStatus`',
      ),
      (
        'abstract final String title;\n  @Action()\n  void _rename({required String title});',
        'must be an abstract, non-generic Future<void> method',
      ),
      (
        'abstract final String title;\n  void beginEdit();\n  '
            '@Action()\n  Future<void> rename({required String title});',
        '`beginEdit` is reserved for the generated typed edit draft',
      ),
      (
        'abstract final String title;\n  '
            '@Action()\n  Future<void> edit({required String title});',
        '`edit` is not a semantic action name',
      ),
    ];

    for (final (declaration, expected) in cases) {
      final source =
          '''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  $declaration
}

final class Account {}
enum GoalStatus { active, completed }
enum OtherStatus { completed }
''';
      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse, reason: declaration);
      expect(result.errors.join('\n'), contains(expected), reason: declaration);
    }
  });

  test('rejects private persisted fields across generated libraries', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  abstract final String _secret;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Persisted entity fields must be public'),
    );
  });

  test('rejects an action that reuses the inferred remove command', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  abstract final bool archived;

  @Action(values: [ActionValue(#archived, true)])
  Future<void> remove();
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('conflicts with a SyncCommand method of the same name'),
    );
  });

  test('canonicalizes action timestamps before optimistic storage', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  abstract final DateTime? scheduledAt;

  @Action()
  Future<void> reschedule({required DateTime? scheduledAt});
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('final nextScheduledAt = scheduledAt?.toUtc();'),
            contains('_scheduledAtStore.value = nextScheduledAt;'),
          ]),
        ),
      },
    );
  });

  test('rejects persisted collection fields', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

enum ReminderInterval { oneDay, twoDays }

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  final List<String> labels = const [];
  final List<bool> flags = const [true];
  final List<int> ranks = const [1, 2];
  final List<ReminderInterval> reminders = const [ReminderInterval.oneDay];
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Persisted collection field `labels` is not supported'),
    );
  });

  test('rejects ambiguous or relational collection shapes', () async {
    final cases = <(String, String)>[
      (
        'final List<String?> values = const [];',
        'Persisted collection field `values` is not supported',
      ),
      (
        'final List<double> values = const [];',
        'Persisted collection field `values` is not supported',
      ),
      (
        'final List<DateTime> values = const [];',
        'Persisted collection field `values` is not supported',
      ),
      (
        'final List<LocalId<Tag>> values = const [];',
        'Persisted collection field `values` is not supported',
      ),
      (
        'final List<List<String>> values = const [];',
        'Persisted collection field `values` is not supported',
      ),
      (
        '@Indexed()\n  final List<String> values = const [];',
        'Persisted collection field `values` is not supported',
      ),
    ];

    for (final (declaration, expected) in cases) {
      final source =
          '''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  $declaration
}

final class Account {}
final class Tag {}
''';
      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse, reason: declaration);
      expect(result.errors.join('\n'), contains(expected), reason: declaration);
    }
  });

  test('rejects collection persistence before compound indexes', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  indexes: [CompoundIndex([#values, #name])],
)
abstract class Note implements OwnedBy<Note, Account> {
  final List<String> values = const [];
  final String name = '';
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Persisted collection field `values` is not supported'),
    );
  });

  test(
    'infers every mechanical entity default from Dart declarations',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  @Persisted(sinceProtocolVersion: 2)
  final bool pinned = true;

}

final class Account {}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/note.entity.g.dart': decodedMatches(
            allOf([
              contains("String get tableName => 'notes'"),
              contains('int get protocolVersion => 2'),
              contains('Future<void> remove()'),
              contains('Future<void> restore()'),
              contains("name: 'serverVersion'"),
              isNot(contains('serverGenerated:')),
              isNot(contains('@DriftDatabase')),
            ]),
          ),
        },
      );
    },
  );

  test(
    'generates closed String value constraints from one annotation',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

const colors = ['red', 'blue'];

@Entity(cardinality: Cardinality.bounded)
abstract class Tag implements OwnedBy<Tag, Account> {
  @Persisted(allowedValues: colors)
  final String color = 'red';
}

final class Account {}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source, fileName: 'tag.dart'),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/tag.entity.g.dart': decodedMatches(
            allOf([
              contains(r"CHECK (color IN (\'red\', \'blue\'))"),
              contains("!(const {'red', 'blue'}).contains(color)"),
            ]),
          ),
        },
      );
    },
  );

  test('rejects invalid closed String value declarations', () async {
    final cases = <(String, String)>[
      (
        "@Persisted(allowedValues: const ['1'])\n  final int value = 1;",
        '`allowedValues` is only valid for String fields.',
      ),
      (
        "@Persisted(allowedValues: const ['one', 'one'])\n"
            "  final String value = 'one';",
        '`allowedValues` must not contain duplicates.',
      ),
      (
        "@Persisted(minLength: 2, allowedValues: const [''])\n"
            "  final String value = '';",
        'must satisfy its length bounds.',
      ),
      (
        "@Persisted(allowedValues: const ['one'])\n  final String value = 'two';",
        'must be in `allowedValues`.',
      ),
    ];

    for (final (declaration, expected) in cases) {
      final source =
          '''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  $declaration
}

final class Account {}
''';
      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse, reason: declaration);
      expect(result.errors.join('\n'), contains(expected), reason: declaration);
    }
  });

  test('supports whitespace-significant text from one constraint', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity()
abstract class Operation implements OwnedBy<Operation, Account> {
  @Persisted(minLength: 1, allowWhitespace: true)
  abstract final String text;
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'operation.dart'),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/operation.entity.g.dart': decodedMatches(
          allOf([
            contains("'CHECK (length(text) >= 1)'"),
            contains('allowWhitespace: true'),
            contains('text.length < 1'),
            isNot(contains('text.trim().length < 1')),
          ]),
        ),
      },
    );
  });

  test('generates canonical String normalization across every boundary', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  @Persisted(
    minLength: 1,
    normalization: FieldNormalization.trim,
  )
  final String title = 'Untitled';

  @Persisted(normalization: FieldNormalization.trimToNull)
  final String? summary = null;
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('normalization: FieldNormalization.trim,'),
            contains('normalization: FieldNormalization.trimToNull,'),
            contains('normalize: (value) => (value).trim(),'),
            contains(
              'normalize: (value) => normalizeTrimmedStringToNull(value),',
            ),
            contains("'CHECK (title = trim(title))'"),
            contains(
              "'CHECK (summary IS NULL OR (summary = trim(summary) AND length(summary) > 0))'",
            ),
            contains('decode: (source) => ((source)! as String).trim(),'),
            contains('normalizeTrimmedStringToNull(source as String?)'),
          ]),
        ),
      },
    );

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          contains('"normalization": "trimToNull"'),
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains('check (title = btrim(title))'),
            contains(
              'check (summary is null or (summary = btrim(summary) and char_length(summary) > 0))',
            ),
          ]),
        ),
      },
    );
  });

  test('rejects unsafe String normalization declarations', () async {
    final cases = <(String, String)>[
      (
        '@Persisted(normalization: FieldNormalization.trim)\n'
            '  final int value = 1;',
        'only for persisted String fields',
      ),
      (
        '@Persisted(normalization: FieldNormalization.trimToNull)\n'
            "  final String value = '';",
        'requires a nullable String field',
      ),
      (
        '@Persisted(normalization: FieldNormalization.trim, '
            'allowWhitespace: true)\n'
            "  final String value = '';",
        'cannot also set allowWhitespace',
      ),
      (
        '@Persisted(normalization: FieldNormalization.trim, '
            "defaultValue: ' spaced ')\n"
            '  abstract final String value;',
        'default must already be trimmed',
      ),
    ];

    for (final (declaration, expected) in cases) {
      final source =
          '''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  $declaration
}

final class Account {}
''';
      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse, reason: declaration);
      expect(result.errors.join('\n'), contains(expected), reason: declaration);
    }
  });

  test(
    'accepts an exceptional complete grant set directly on Entity',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.delete, RlsPrincipal.owner),
  ],
)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {}

final class Account {}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
        outputs: {'nodus|lib/note.entity.g.dart': decodedMatches(anything)},
      );
    },
  );

  test('accepts an explicit authenticated graph-sync override', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.unbounded,
  authenticatedReadSync: AuthenticatedReadSync.graph,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.authenticated),
  ],
)
abstract class Note implements OwnedBy<Note, Account> {}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {'nodus|lib/note.entity.g.dart': decodedMatches(anything)},
    );
  });

  test('rejects authenticated sync config without its read grant', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  authenticatedReadSync: AuthenticatedReadSync.onDemand,
)
abstract class Note implements OwnedBy<Note, Account> {}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains(
        '`authenticatedReadSync` is only meaningful with an authenticated '
        'select grant.',
      ),
    );
  });

  test('infers computed getters as non-persistent domain behavior', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  abstract final String body;

  bool get isBlank => body.trim().isEmpty;
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains("name: 'body'"),
            isNot(contains("name: 'isBlank'")),
            isNot(contains('get isBlank =>')),
          ]),
        ),
      },
    );
  });

  test('infers enum storage, codec, default, and constraints', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

enum NoteKind { idea, finalDecision }

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  final NoteKind kind = NoteKind.idea;
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('NoteKind kind = NoteKind.idea'),
            contains('encode: (value) => switch (value)'),
            contains("'final_decision' => NoteKind.finalDecision"),
            contains("NoteKind.finalDecision => 'final_decision'"),
            contains('CHECK (kind IN ('),
            contains('idea'),
            contains('final_decision'),
            contains('PersistedEqualityEntityField<Note, NoteKind>'),
          ]),
        ),
      },
    );
  });

  test(
    'server-authoritative fields are read-only and omitted from creates',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

enum ReviewStatus { open, resolved }

@Entity(cardinality: Cardinality.bounded)
abstract class Review implements OwnedBy<Review, Account> {
  abstract final String message;

  @Persisted(authority: FieldAuthority.server)
  final ReviewStatus status = ReviewStatus.open;
}

final class Account {}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source, fileName: 'review.dart'),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/review.entity.g.dart': decodedMatches(
            allOf([
              contains("name: 'status'"),
              contains('inCreatePayload: false'),
              contains('protocolDefault: \'open\''),
              contains(
                'Future<Review> create({\n'
                '    LocalId<Review>? id,\n'
                '    required String message,\n'
                '    DateTime? deletedAt,\n'
                '  })',
              ),
              contains('ReviewStatus status = ReviewStatus.open'),
              isNot(contains('set status(')),
            ]),
          ),
        },
      );
    },
  );

  test(
    'supports server-maintained read-only entities without push RPCs',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [RlsGrant(RlsOperation.select, RlsPrincipal.owner)],
)
abstract class Progress implements OwnedBy<Progress, Account> {
  @Persisted(
    authority: FieldAuthority.server,
    defaultValue: 0,
    minValue: 0,
  )
  abstract final int count;
}

final class Account {}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        _sources(source, fileName: 'progress.dart'),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains('create table if not exists public.progresses'),
              predicate<String>(
                (sql) => changeRecipientsCase(
                  sql,
                  'Progress',
                ).contains('return query select p_owner_id;'),
                'addresses progress to its owner',
              ),
              isNot(contains('push_progresses_operations')),
              isNot(contains('upcast_progresses_operation')),
            ]),
          ),
        },
      );
    },
  );

  test('rejects mutable persisted fields', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Review implements OwnedBy<Review, Account> {
  @Persisted(authority: FieldAuthority.server)
  String status = 'open';
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'review.dart'),
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Persisted entity field `status` must be declared final'),
    );
  });

  test('rejects non-null server authority without a default', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Review implements OwnedBy<Review, Account> {
  @Persisted(authority: FieldAuthority.server)
  abstract final String status;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'review.dart'),
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains(
        'Non-null server-authoritative `status` needs a local and SQL default',
      ),
    );
  });

  test('generates nullable and required integer bounds', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  @Persisted(defaultValue: 0, minValue: 0, maxValue: 1439)
  abstract final int minute;

  @Persisted(minValue: 1, maxValue: 10)
  abstract final int? optionalRank;

}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains("'CHECK (minute >= 0)'"),
            contains("'CHECK (minute <= 1439)'"),
            contains('if (nextMinute < 0)'),
            contains('if (nextOptionalRank != null && nextOptionalRank < 1)'),
            contains('remoteMinute = NoteFields.minute.decode'),
          ]),
        ),
      },
    );
  });

  test('infers native finite real storage and numeric bounds', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  @Persisted(defaultValue: 50.0, minValue: 0, maxValue: 100)
  abstract final double score;

  @Persisted(minValue: 0, maxValue: 100)
  abstract final double? optionalScore;

}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('RealColumn get score =>'),
            contains("real().named('score')"),
            contains('kind: EntityFieldKind.real'),
            contains("'CHECK (score >= 0)'"),
            contains(
              'if (nextOptionalScore != null && nextOptionalScore > 100)',
            ),
            contains('required double? optionalScore'),
            contains('double score = 50.0'),
          ]),
        ),
      },
    );
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains('score double precision not null default 50.0'),
            contains('optional_score double precision'),
            contains('check (score <= 100)'),
          ]),
        ),
      },
    );
  });

  test('generates a typed cross-field numeric invariant', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class TimeBlock implements OwnedBy<TimeBlock, Account>, SoftDeletable {
  abstract final int startMinutes;

  @Persisted(greaterThan: #startMinutes)
  abstract final int endMinutes;

}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains("'CHECK (end_minutes > start_minutes)'"),
            contains('if ((endMinutes) <= (startMinutes))'),
            contains(
              'if ((endMinutesChanged ? nextEndMinutes : endMinutes) <=',
            ),
            contains(
              '(startMinutesChanged ? nextStartMinutes : startMinutes))',
            ),
            contains('hasEndMinutes ? remoteEndMinutes : endMinutes'),
            contains('hasStartMinutes ? remoteStartMinutes : startMinutes'),
          ]),
        ),
      },
    );
  });

  test(
    'generates an inclusive nullable cross-field numeric invariant',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class NumericRange implements OwnedBy<NumericRange, Account>, SoftDeletable {
  abstract final double? minimum;

  @Persisted(greaterThanOrEqual: #minimum)
  abstract final double? maximum;

}

final class Account {}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/note.entity.g.dart': decodedMatches(
            allOf([
              contains("'CHECK (maximum >= minimum)'"),
              contains('_generatedCrossFieldMaximumValue != null &&'),
              contains('_generatedCrossFieldMinimumForMaximumValue != null &&'),
              contains('_generatedCrossFieldMaximumValue <'),
              contains(
                "message: 'Must be greater than or equal to `minimum`.'",
              ),
            ]),
          ),
        },
      );
      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            contains('check (maximum >= minimum)'),
          ),
        },
      );
    },
  );

  test(
    'promotes nullable cross-field values before numeric comparison',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class TimeBlock implements OwnedBy<TimeBlock, Account>, SoftDeletable {
  abstract final int? startMinutes;

  @Persisted(greaterThan: #startMinutes, requires: #startMinutes)
  abstract final int? endMinutes;

}

final class Account {}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/note.entity.g.dart': decodedMatches(
            allOf([
              contains('final _generatedCrossFieldEndMinutesValue ='),
              contains(
                'final _generatedCrossFieldStartMinutesForEndMinutesValue =',
              ),
              contains('(hasEndMinutes ? remoteEndMinutes : endMinutes)'),
              contains('(hasStartMinutes'),
              contains('? remoteStartMinutes'),
              contains(': startMinutes);'),
              contains('_generatedCrossFieldEndMinutesValue != null &&'),
              contains(
                '_generatedCrossFieldStartMinutesForEndMinutesValue != '
                'null &&',
              ),
              contains('_generatedCrossFieldEndMinutesValue <='),
              contains(
                "'CHECK (end_minutes IS NULL OR start_minutes IS NOT NULL)'",
              ),
              contains("message: 'Requires `startMinutes`.'"),
            ]),
          ),
        },
      );
    },
  );

  test('generates a typed cross-field inequality invariant', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Review implements OwnedBy<Review, Account> {
  @Persisted(notEqualTo: #ownerId)
  abstract final LocalId<Account> reviewerId;
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains(
              "'CHECK (reviewer_id IS NULL OR owner_id IS NULL OR reviewer_id <> owner_id)'",
            ),
            contains('if ((reviewerId) == (ownerId))'),
            contains('Must differ from `ownerId`.'),
          ]),
        ),
      },
    );
  });

  test('generates mutually exclusive nullable fields across storage', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  exclusiveFieldGroups: [ExclusiveFieldGroup([#goalId, #habitId])],
)
abstract class Reward implements OwnedBy<Reward, Account> {
  abstract final LocalId<Goal>? goalId;
  abstract final LocalId<Habit>? habitId;
}

final class Account {}
final class Goal {}
final class Habit {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains(
              "'CHECK (CASE WHEN goal_id IS NOT NULL THEN 1 ELSE 0 END + "
              "CASE WHEN habit_id IS NOT NULL THEN 1 ELSE 0 END <= 1)'",
            ),
            contains(
              '((goalId) != null ? 1 : 0) + '
              '((habitId) != null ? 1 : 0) > 1',
            ),
            contains('hasGoalId'),
            contains('remoteGoalId'),
            contains('hasHabitId'),
            contains('remoteHabitId'),
          ]),
        ),
      },
    );
  });

  test('generates an exactly-one nullable field group', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  exclusiveFieldGroups: [
    ExclusiveFieldGroup([#taskId, #habitId], allowNone: false),
  ],
)
abstract class NextAction implements OwnedBy<NextAction, Account> {
  abstract final LocalId<Task>? taskId;
  abstract final LocalId<Habit>? habitId;
}

final class Account {}
final class Task {}
final class Habit {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains(
              'CHECK (CASE WHEN task_id IS NOT NULL THEN 1 ELSE 0 END + '
              'CASE WHEN habit_id IS NOT NULL THEN 1 ELSE 0 END = 1)',
            ),
            contains('Exactly one of `taskId`, `habitId` may be set.'),
          ]),
        ),
      },
    );
  });

  test('flattens one sealed persisted variant into native columns', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

sealed class NextTarget {
  const NextTarget();
}

final class TaskTarget extends NextTarget {
  const TaskTarget(this.taskId);

  final LocalId<Task> taskId;
}

final class HabitTarget extends NextTarget {
  const HabitTarget({required this.habitId, this.note});

  final LocalId<Habit> habitId;

  @Persisted(maxLength: 80)
  final String? note;
}

@Entity(
  cardinality: Cardinality.bounded,
  indexes: [
    CompoundIndex([#taskId, #key], unique: true, exactLookup: true),
  ],
)
abstract class NextAction implements OwnedBy<NextAction, Account> {
  @PersistedVariant()
  abstract final NextTarget target;

  abstract final String key;
}

final class Account {}
final class Task {}
final class Habit {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('required NextTarget target,'),
            contains('NextTarget get target'),
            contains('return TaskTarget(_taskIdStore.value!);'),
            contains(
              'return HabitTarget(habitId: _habitIdStore.value!, '
              'note: _noteStore.value);',
            ),
            contains('(target as TaskTarget).taskId'),
            contains('(target as HabitTarget).habitId'),
            contains('NextAction? byTaskIdAndKey('),
            contains('entity.target is TaskTarget'),
            contains('(entity.target as TaskTarget).taskId'),
            isNot(contains('entity.taskId')),
            contains(
              'CHECK (CASE WHEN habit_id IS NOT NULL THEN 1 ELSE 0 END + '
              'CASE WHEN task_id IS NOT NULL THEN 1 ELSE 0 END = 1)',
            ),
            contains("field: 'target'"),
          ]),
        ),
      },
    );
  });

  test(
    'preserves sealed variant references in graph and SQL metadata',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/habit.dart';
import 'package:nodus/task.dart';

sealed class NextTarget {
  const NextTarget();
}

final class TaskTarget extends NextTarget {
  const TaskTarget(this.taskId);

  @Reference(onDelete: ReferenceDeleteAction.setNull)
  final LocalId<Task> taskId;
}

final class HabitTarget extends NextTarget {
  const HabitTarget(this.habitId);

  @Reference(onDelete: ReferenceDeleteAction.restrict)
  final LocalId<Habit> habitId;
}

@Entity(cardinality: Cardinality.bounded)
abstract class NextAction implements OwnedBy<NextAction, Account> {
  @PersistedVariant()
  abstract final NextTarget? target;
}
''';
      final sources = _sources(source, fileName: 'next_action.dart')
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/task.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Task implements OwnedBy<Task, Account> {}
'''
        ..['nodus|lib/habit.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Habit implements OwnedBy<Habit, Account> {}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/habit.entity.g.dart': decodedMatches(anything),
          'nodus|lib/task.entity.g.dart': decodedMatches(anything),
          'nodus|lib/next_action.entity.g.dart': decodedMatches(
            allOf([
              contains(
                '(this.generatedAccess as NextActionRecord).habitId?.value',
              ),
              contains(
                '(this.generatedAccess as NextActionRecord).taskId?.value',
              ),
            ]),
          ),
        },
      );
      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains('NextActionList.forHabit'),
              contains('NextActionList.forTask'),
            ]),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains('habit_id uuid'),
              contains('task_id uuid'),
              contains(
                'check ((((habit_id is not null)::integer) + '
                '((task_id is not null)::integer)) <= 1)',
              ),
              contains(
                'habit_id uuid references public.habits (id) on delete restrict',
              ),
              contains(
                'task_id uuid references public.tasks (id) on delete set null',
              ),
            ]),
          ),
        },
      );
    },
  );

  test('rejects ambiguous persisted variant declarations', () async {
    final declarations = <({String source, String message})>[
      (
        source: r'''
import 'package:nodus/nodus.dart';

abstract class Target {
  const Target();
}

final class AlphaTarget extends Target {
  const AlphaTarget(this.alpha);
  final int alpha;
}

final class BetaTarget extends Target {
  const BetaTarget(this.beta);
  final int beta;
}

@Entity(cardinality: Cardinality.bounded)
abstract class Selection implements OwnedBy<Selection, Account> {
  @PersistedVariant()
  abstract final Target target;
}

final class Account {}
''',
        message: 'must have a sealed class type',
      ),
      (
        source: r'''
import 'package:nodus/nodus.dart';

sealed class Target {
  const Target();
}

final class AlphaTarget extends Target {
  const AlphaTarget(this.value);
  final int value;
}

final class BetaTarget extends Target {
  const BetaTarget(this.value);
  final int value;
}

@Entity(cardinality: Cardinality.bounded)
abstract class Selection implements OwnedBy<Selection, Account> {
  @PersistedVariant()
  abstract final Target target;
}

final class Account {}
''',
        message: 'Component names must be unique across variants',
      ),
      (
        source: r'''
import 'package:nodus/nodus.dart';

sealed class Target {
  const Target();
}

final class EmptyTarget extends Target {
  const EmptyTarget();
}

final class ValueTarget extends Target {
  const ValueTarget(this.value);
  final int value;
}

@Entity(cardinality: Cardinality.bounded)
abstract class Selection implements OwnedBy<Selection, Account> {
  @PersistedVariant()
  abstract final Target? target;
}

final class Account {}
''',
        message: 'one empty case only when the entity field is non-nullable',
      ),
    ];

    for (final declaration in declarations) {
      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(declaration.source),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse, reason: declaration.message);
      expect(result.errors.join('\n'), contains(declaration.message));
    }

    final unsafeSetNullSources =
        _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/task.dart';

sealed class Target {
  const Target();
}

final class TaskTarget extends Target {
  const TaskTarget(this.taskId, this.label);

  @Reference(onDelete: ReferenceDeleteAction.setNull)
  final LocalId<Task> taskId;
  final String label;
}

final class TextTarget extends Target {
  const TextTarget(this.text);
  final String text;
}

@Entity(cardinality: Cardinality.bounded)
abstract class Selection implements OwnedBy<Selection, Account> {
  @PersistedVariant()
  abstract final Target? target;
}

final class Account {}
''', fileName: 'selection.dart')
          ..['nodus|lib/task.dart'] = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Task implements OwnedBy<Task, Account> {}

final class Account {}
''';
    final unsafeSetNull = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      unsafeSetNullSources,
      rootPackage: 'nodus',
    );
    expect(unsafeSetNull.succeeded, isFalse);
    expect(unsafeSetNull.errors.join('\n'), contains('single-component case'));
  });

  test('generates a canonical date-only codec and typed field', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Plan implements OwnedBy<Plan, Account> {
  abstract final LocalDate planDate;
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('kind: EntityFieldKind.date'),
            contains('encode: (value) => value.value'),
            contains('LocalDate.parse((source)! as String)'),
            contains('PersistedComparableEntityField<Plan, LocalDate>'),
          ]),
        ),
      },
    );
  });

  test('rejects invalid mutually exclusive field declarations', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  exclusiveFieldGroups: [ExclusiveFieldGroup([#goalId, #missing])],
)
abstract class Reward implements OwnedBy<Reward, Account> {
  abstract final LocalId<Goal> goalId;
}

final class Account {}
final class Goal {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      anyOf(contains('is not persisted'), contains('must be nullable')),
    );
  });

  test('rejects an invalid cross-field numeric invariant', () async {
    const missingSource = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  @Persisted(greaterThan: #missing)
  abstract final int rank;
}

final class Account {}
''';
    final missing = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(missingSource),
      rootPackage: 'nodus',
    );
    expect(missing.succeeded, isFalse);
    expect(missing.errors.join('\n'), contains('must name another'));

    const incompatibleSource = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  abstract final String title;

  @Persisted(greaterThan: #title)
  abstract final int rank;
}

final class Account {}
''';
    final incompatible = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(incompatibleSource),
      rootPackage: 'nodus',
    );
    expect(incompatible.succeeded, isFalse);
    expect(
      incompatible.errors.join('\n'),
      contains('between fields of the same numeric type'),
    );
  });

  test('rejects an incompatible inclusive numeric invariant', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class NumericRange implements OwnedBy<NumericRange, Account>, SoftDeletable {
  abstract final String minimum;

  @Persisted(greaterThanOrEqual: #minimum)
  abstract final double maximum;
}

final class Account {}
''';
    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('between fields of the same numeric type'),
    );
  });

  test('rejects an invalid nullable field dependency', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  abstract final int? start;

  @Persisted(requires: #missing)
  abstract final int? end;
}

final class Account {}
''';
    final missing = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(missing.succeeded, isFalse);
    expect(missing.errors.join('\n'), contains('must name another'));

    const nonNullableSource = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  abstract final int? start;

  @Persisted(requires: #start)
  abstract final int end;
}

final class Account {}
''';
    final nonNullable = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(nonNullableSource),
      rootPackage: 'nodus',
    );
    expect(nonNullable.succeeded, isFalse);
    expect(
      nonNullable.errors.join('\n'),
      contains('only meaningful between nullable fields'),
    );
  });

  test('rejects invalid numeric bounds and defaults', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  @Persisted(minValue: 10, maxValue: 5)
  final int rank = 0;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(result.errors.join('\n'), contains('cannot be less than'));
  });

  test('rejects persisted types without a complete generated codec', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  abstract final Money budget;
}

extension type Money(int cents) {}
final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Unsupported persisted type `Money`'),
    );
  });

  test('infers native storage for persisted scalar value objects', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

final class Money implements PersistedScalarValue<int> {
  const Money(this.cents);

  const Money.fromScalar(this.cents);

  final int cents;

  @override
  int toScalar() => cents;
}

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  @Persisted(defaultValue: 0, minValue: 0, maxValue: 1000000)
  abstract final Money budget;

  @Persisted(minValue: 0, maxValue: 1000000)
  abstract final Money? estimate;

}

final class Account {}
''';

    final sources = _sources(source);
    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('IntColumn get budget =>'),
            contains("integer().named('budget')"),
            contains('kind: EntityFieldKind.integer'),
            contains('Money budget = const Money.fromScalar(0)'),
            contains('Money.fromScalar(switch (source)'),
            contains('value.toScalar()'),
            contains('nextEstimate?.toScalar()'),
            contains('final validatedEstimate = remoteEstimate?.toScalar();'),
            contains('validatedEstimate != null &&'),
            contains('EqualityEntityField<Note, Money>'),
            isNot(contains('json_valid(budget)')),
          ]),
        ),
      },
    );
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains('budget bigint not null default 0'),
            contains('check (budget >= 0)'),
            contains('check (budget <= 1000000)'),
            contains('estimate bigint'),
            isNot(contains('budget jsonb')),
          ]),
        ),
      },
    );
  });

  test('rejects incomplete persisted scalar value contracts', () async {
    final cases = <(String, String)>[
      (
        '''
final class Money implements PersistedScalarValue<int> {
  @override int toScalar() => 0;
}
''',
        'must expose exactly one named `fromScalar` constructor',
      ),
      (
        '''
final class Money implements PersistedScalarValue<List<Object?>> {
  Money.fromScalar(List<Object?> value);
  @override List<Object?> toScalar() => const [];
}
''',
        'Use String, bool, int, or double',
      ),
      (
        '''
final class Money implements PersistedScalarValue<int> {
  Money.fromScalar(num value);
  @override int toScalar() => 0;
}
''',
        'must accept one required positional',
      ),
      (
        '''
class Money implements PersistedScalarValue<int> {
  Money.fromScalar(int value);
  @override int toScalar() => 0;
}
''',
        'must be a concrete final value type',
      ),
      (
        '''
final class Money implements PersistedScalarValue<int> {
  Money.fromScalar(this.value);
  final int value;
  @override int toScalar() => value;
}
''',
        'must be const for the generated optional parameter default',
      ),
    ];

    for (final (valueDeclaration, message) in cases) {
      final source =
          '''
import 'package:nodus/nodus.dart';

$valueDeclaration

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  @Persisted(defaultValue: 0)
  abstract final Money budget;
}

final class Account {}
''';
      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse);
      expect(result.errors.join('\n'), contains(message));
    }
  });

  test('rejects JSON and object persistence', () async {
    const cases = <(String, String)>[
      ('JsonMap', 'Map<String, Object?>'),
      ('Metadata', 'Metadata'),
    ];
    for (final (fieldType, diagnosticType) in cases) {
      final source =
          '''
import 'package:nodus/nodus.dart';

final class Metadata {
  const Metadata();
}

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  abstract final $fieldType metadata;
}

final class Account {}
''';

      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse);
      expect(
        result.errors.join('\n'),
        contains('Unsupported persisted type `$diagnosticType`'),
      );
    }
  });

  test('rejects explicit defaults that disagree with the Dart type', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  @Persisted(defaultValue: 1)
  abstract final String title;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('defaultValue must be a `String` constant'),
    );
  });

  test('generates entities without a handwritten graph declaration', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source, includeGraph: false),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isTrue);
    expect(
      result.outputs,
      contains(AssetId('nodus', 'lib/note.entity.g.dart')),
    );
  });

  test('infers one package graph from nodus.lock', () async {
    const source = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {}
''';
    final sources = _sources(source, includeGraph: false)
      ..[r'nodus|$package$'] = ''
      ..['nodus|lib/account.dart'] = r'''
import 'package:nodus/nodus.dart';

@Entity(ownership: Ownership.identity)
abstract class Account implements OwnedBy<Account, Account> {
  @Persisted(defaultValue: false)
  abstract final bool onboardingCompleted;
  abstract final DateTime createdAt;
  abstract final DateTime updatedAt;
}
'''
      ..['nodus|nodus.lock'] = '''
{
  "formatVersion": 1,
  "packageName": "nodus",
  "graphName": "Nodus",
  "schemaVersion": 1,
  "schemaFingerprint": null,
  "targets": ["supabase"],
  "defaultTarget": "supabase"
}
''';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(
          allOf([
            contains("export 'package:nodus/nodus_flutter.dart';"),
            contains("export 'src/generated/nodus.runtime.g.dart';"),
            contains('// Schema fingerprint: '),
          ]),
        ),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('final class NodusEntityGraph'),
            contains('enum NodusSyncTarget { supabase }'),
            contains("part 'nodus.runtime.g.drift.dart';"),
            contains('static Future<NodusEntityGraph> openWithConnectors'),
            contains('static Future<NodusEntityGraph> openSupabase'),
            contains('definition: context.definition'),
            contains('// Schema fingerprint: '),
          ]),
        ),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          contains('"graph": "Nodus"'),
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(
          allOf([
            contains('final class NodusTestHarness'),
            contains("entityType: 'Account'"),
            contains('entityId: resolvedAccountId.value'),
            contains('await entityGraph.sync();'),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          contains('create table if not exists public.notes'),
        ),
      },
    );
  });

  test('infers a managed connector factory for a custom target', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {}

final class Account {}
''';
    final sources = _sources(source, includeGraph: false)
      ..[r'nodus|$package$'] = ''
      ..['nodus|nodus.lock'] = '''
{
  "formatVersion": 1,
  "packageName": "nodus",
  "graphName": "Nodus",
  "schemaVersion": 1,
  "schemaFingerprint": null,
  "targets": ["rest_api"],
  "defaultTarget": "rest_api"
}
''';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(
          contains("export 'src/generated/nodus.runtime.g.dart';"),
        ),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains("import 'package:nodus/nodus_flutter.dart';"),
            isNot(contains("package:nodus/nodus_supabase.dart")),
            contains('enum NodusSyncTarget { restApi }'),
            contains('static Future<NodusEntityGraph> openRestApi'),
            contains('required SyncConnector<PushPullSyncAdapter> connector'),
            contains('definition: NodusMetadata.restApiSyncDefinition'),
            contains('syncAdapters.bind()'),
          ]),
        ),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          allOf([contains('"targets"'), contains('"rest_api"')]),
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(
          contains('final InMemorySyncBackend restApi'),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          contains('No sync target named `supabase`'),
        ),
      },
    );
  });

  test('rejects collaborator grants without collaboration opt-in', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.collaborator),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.delete, RlsPrincipal.owner),
  ],
)
abstract class Note implements OwnedBy<Note, Account> {}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('requires CollaborationAccess metadata'),
    );
  });

  test('accepts immutable typed participant access fields', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.participant),
  ],
)
abstract class Invitation implements OwnedBy<Invitation, Account> {
  @AccessParticipant()
  abstract final LocalId<Account> inviteeId;

  @Persisted(defaultValue: InvitationStatus.pending, transitions: [
    AllowedTransition(
      InvitationStatus.pending,
      InvitationStatus.accepted,
      by: [RlsPrincipal.participant],
    ),
    AllowedTransition(InvitationStatus.pending, InvitationStatus.declined),
  ])
  abstract final InvitationStatus status;

  @Action(values: [ActionValue(#status, InvitationStatus.accepted)])
  Future<void> accept();

  @Action(values: [ActionValue(#status, InvitationStatus.declined)])
  Future<void> decline();
}

final class Account {}
enum InvitationStatus { pending, accepted, declined }
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isTrue, reason: result.errors.join('\n'));
  });

  test('a fieldless component that names relationship update lets the '
      "aggregate's editors write its members", () async {
    final sources =
        _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/document.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess(),
)
abstract class Page implements OwnedBy<Page, Account> {
  abstract final String title;

  @Composition(inverse: 'page')
  abstract final LocalId<Document> documentId;
}
''', fileName: 'page.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}'
          ..['nodus|lib/document.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  grants: [
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.relationship),
    RlsGrant(RlsOperation.update, RlsPrincipal.relationship),
  ],
)
abstract class Document implements OwnedBy<Document, Account>, Component {}
'''
          ..['nodus|lib/line.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/document.dart';

@Entity(
  grants: [
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.insert, RlsPrincipal.reference),
    RlsGrant(RlsOperation.select, RlsPrincipal.reference),
    RlsGrant(RlsOperation.update, RlsPrincipal.reference),
    RlsGrant(RlsOperation.delete, RlsPrincipal.reference),
  ],
)
abstract class Line implements OwnedBy<Line, Account>, SoftDeletable {
  @OwnerReference()
  @AccessReference()
  @Reference(
    inverse: 'lines',
    onDelete: ReferenceDeleteAction.cascade,
    inverseCardinality: Cardinality.bounded,
    aggregateMember: true,
  )
  abstract final LocalId<Document> documentId;

  abstract final String text;
}
''';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains(
              'create or replace function '
              'public.is_documents_relationship_update(p_id uuid)',
            ),
            contains(
              "public.is_documents_relationship_update((current_operation "
              "-> 'patch' ->> 'documentId')::uuid)",
            ),
          ]),
        ),
      },
    );
  });

  test(
    'composition derives one aggregate-owned component relationship',
    () async {
      final sources =
          _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/document.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess(),
)
abstract class Task implements OwnedBy<Task, Account> {
  @Composition(inverse: 'task')
  abstract final LocalId<Document> documentId;

  @Composition(inverse: 'summaryTask')
  abstract final LocalId<Document> summaryId;

  abstract final DateTime updatedAt;
}
''', fileName: 'task.dart')
            ..['nodus|lib/account.dart'] = 'final class Account {}'
            ..['nodus|lib/document.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity()
abstract class Document implements OwnedBy<Document, Account>, Component {
  abstract final String body;

}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/document.entity.g.dart': decodedMatches(
            allOf([
              contains('if (!_engine.isInMutationTransaction)'),
              contains('A Component must be created inside an entity-graph'),
              contains('Future<Document> create({'),
              contains('required String body'),
              contains('DateTime? get deletedAt {'),
              contains(
                "assert(debugEntityFieldRead('Document', 'deletedAt'));",
              ),
              contains('DocumentFields.deletedAt.isNull'),
              isNot(contains('OrderRank get generatedOrderRank')),
              contains('principals: const [RlsPrincipal.owner]'),
              contains('principals: const [RlsPrincipal.relationship]'),
              contains("throw UnsupportedError('Document has no updatedAt.')"),
            ]),
          ),
          'nodus|lib/task.entity.g.dart': decodedMatches(
            allOf([
              contains('Future<void> touchGeneratedUpdatedAt() {'),
              contains('patch: TaskFields.updatedAt.patch(mutationTime),'),
              contains('syncPatch: TypedEntityPatch<Task>.empty(),'),
              contains('composition: true'),
              contains('ReferenceDeleteAction.restrict'),
              contains(
                'CREATE UNIQUE INDEX tasks_document_id_active_idx ON tasks '
                '(document_id) WHERE deleted_at IS NULL',
              ),
            ]),
          ),
        },
      );

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains('CREATE TRIGGER tasks_document_id_composition_insert'),
              contains('Composition component owner mismatch'),
              contains('Component identity already belongs to an aggregate'),
              contains('CREATE TRIGGER tasks_document_id_composition_cleanup'),
              contains('WHERE NEW.summary_id = NEW.document_id'),
              contains('await configured.onCreate(m);'),
              contains('_installCompositionTriggers(replace: false)'),
              contains('throw LocalStoreNewerThanAppException('),
              contains('await configured.onUpgrade(m, from, to);'),
              contains('_installCompositionTriggers(replace: true)'),
              contains(
                'DROP TRIGGER IF EXISTS tasks_document_id_composition_insert',
              ),
              contains(
                'final class DocumentAggregateDraft implements '
                'AggregateMutationDraft<Document>',
              ),
              contains(
                'final class TaskAggregateDraft implements '
                'AggregateMutationDraft<Task>',
              ),
              contains('final document = DocumentAggregateDraft.create('),
              contains('..documentId = document.root.id'),
              contains('..summaryId = summary.root.id'),
              contains('await _document._saveRootTree()'),
              contains('await _summary._saveRootTree()'),
              contains('return root.save()'),
              contains('_partsChanged = rootMutations != partMutations;'),
              contains(
                '_rootChanged =\n'
                '        _entityGraph._coordinator.transactionMutationCount != '
                'rootMutations;',
              ),
              contains(
                'if (_partsChanged && !_rootChanged) {\n'
                '      await root.entity!.generatedAccess'
                '.touchGeneratedUpdatedAt();',
              ),
            ]),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains(
                'document_id uuid not null references public.documents (id) '
                'on delete restrict',
              ),
              contains(
                'create unique index if not exists '
                'tasks_document_id_active_idx',
              ),
              contains(
                "public.is_documents_owner((current_operation -> 'patch' "
                "->> 'documentId')::uuid)",
              ),
              contains('public.is_documents_relationship_select'),
              predicate<String>(
                (sql) => _sqlPolicy(
                  sql,
                  'documents_insert',
                ).contains('(select auth.uid()) = owner_id'),
                'lets owners create documents',
              ),
              predicate<String>(
                (sql) => ['select', 'update', 'delete'].every(
                  (operation) => !_sqlPolicy(
                    sql,
                    'documents_$operation',
                  ).contains('(select auth.uid()) = owner_id'),
                ),
                'gives a composed document no access of its own',
              ),
              predicate<String>(
                (sql) =>
                    _sqlPolicy(sql, 'documents_select').contains(
                      'documents.id in (select '
                      'public.documents_relationship_select_ids())',
                    ) &&
                    _sqlPolicy(sql, 'documents_update').contains(
                      'public.is_documents_relationship_update(documents.id)',
                    ),
                'reaches the document through its composing task',
              ),
              predicate<String>(
                (sql) => _sqlIdSetBody(sql, 'documents_relationship_select_ids')
                    .contains(
                      'select access_path_0.document_id from public.tasks '
                      'access_path_0 where access_path_0.deleted_at is null and '
                      'access_path_0.document_id is not null and '
                      'access_path_0.id in (select '
                      'access_path_0_readable_owner.id from public.tasks '
                      'access_path_0_readable_owner where '
                      'access_path_0_readable_owner.owner_id = '
                      '(select auth.uid()) union select '
                      'access_path_0_readable_collaborator_member.task_id from '
                      'public.task_members',
                    ),
                'lists the documents of the tasks the caller reads',
              ),
              contains('public.is_tasks_owner'),
              contains('public.is_tasks_collaborator'),
              contains('public.enforce_tasks_document_id_composition()'),
              contains('public.cleanup_tasks_document_id_composition()'),
              contains('where new.summary_id = new.document_id'),
              contains('pg_catalog.pg_advisory_xact_lock('),
              contains('pg_catalog.hashtextextended(new.document_id::text, 0)'),
              contains('pg_catalog.hashtextextended(old.document_id::text, 0)'),
            ]),
          ),
        },
      );
    },
  );

  test(
    'composition access keeps nested relationship aliases correlated',
    () async {
      final sources =
          _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/document.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Habit implements OwnedBy<Habit, Account> {
  @Composition()
  abstract final LocalId<Document> documentId;
}
''', fileName: 'habit.dart')
            ..['nodus|lib/account.dart'] = 'final class Account {}'
            ..['nodus|lib/document.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity()
abstract class Document implements OwnedBy<Document, Account>, Component {}
'''
            ..['nodus|lib/goal.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess(),
)
abstract class Goal implements OwnedBy<Goal, Account> {}
'''
            ..['nodus|lib/goal_habit_link.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';
import 'package:nodus/habit.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class GoalHabitLink implements OwnedBy<GoalHabitLink, Account> {
  @OwnerReference()
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal> goalId;

  @AccessTarget()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Habit> habitId;

  @Persisted(defaultValue: true)
  abstract final bool active;
}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains(
                'from public.habits access_path_0 where '
                'access_path_0.document_id = p_id',
              ),
              contains(
                'from public.goal_habit_links '
                'access_path_0_habits_relationship_select_path_0 where '
                'access_path_0_habits_relationship_select_path_0.habit_id = '
                'access_path_0.id',
              ),
              isNot(
                contains(
                  'from public.goal_habit_links access_path_0 where '
                  'access_path_0.habit_id = access_path_0.id',
                ),
              ),
            ]),
          ),
        },
      );
    },
  );

  test('renames Drift getters that collide with table members', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity()
abstract class Paragraph implements OwnedBy<Paragraph, Account> {
  abstract final String text;
  abstract final String textColumn;
  abstract final int integer;
  abstract final double real;
  abstract final bool boolean;
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'paragraph.dart'),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/paragraph.entity.g.dart': decodedMatches(
          allOf([
            contains("TextColumn get id => text().named('id')()"),
            contains(
              "TextColumn get textColumnColumn => text().named('text')()",
            ),
            contains(
              "TextColumn get textColumn => text().named('text_column')()",
            ),
            contains(
              "IntColumn get integerColumn => integer().named('integer')()",
            ),
            contains("RealColumn get realColumn => real().named('real')()"),
            contains(
              "BoolColumn get booleanColumn => boolean().named('boolean')()",
            ),
          ]),
        ),
      },
    );
  });

  test('rejects a composition target without Component capability', () async {
    final sources =
        _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/document.dart';

@Entity()
abstract class Task implements OwnedBy<Task, Account> {
  @Composition()
  abstract final LocalId<Document> documentId;
}
''', fileName: 'task.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}'
          ..['nodus|lib/document.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity()
abstract class Document implements OwnedBy<Document, Account> {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('@Composition target `Document` must implement Component'),
    );
  });

  test('rejects an unattached Component in the entity graph', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity()
abstract class Document implements OwnedBy<Document, Account>, Component {}

final class Account {}
''';

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'document.dart'),
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Component `Document` is not owned by any @Composition field'),
    );
  });

  test('derives relationship access and ownership from typed references', () async {
    const dependencySource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/project.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class ProjectDependency
    implements OwnedBy<ProjectDependency, Account>, SoftDeletable {
  @OwnerReference()
  @AccessReference()
  @Reference(
    inverse: 'dependencies',
    onDelete: ReferenceDeleteAction.cascade,
  )
  abstract final LocalId<Project> projectId;

  @AccessReference()
  @Reference(
    inverse: 'requiredBy',
    onDelete: ReferenceDeleteAction.cascade,
  )
  abstract final LocalId<Project> requiredProjectId;
}
''';
    final sources =
        _sources(dependencySource, fileName: 'project_dependency.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}'
          ..['nodus|lib/project.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess(),
)
abstract class Project implements OwnedBy<Project, Account> {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/project.entity.g.dart': decodedMatches(anything),
        'nodus|lib/project_dependency.entity.g.dart': decodedMatches(
          allOf([
            contains(
              RegExp(
                r'Future<ProjectDependency> create\(\{\s*'
                r'LocalId<ProjectDependency>\? id,\s*'
                r'required LocalId<Project> projectId,\s*'
                r'required LocalId<Project> requiredProjectId,\s*\}\)',
              ),
            ),
            isNot(
              contains(
                "import 'package:nodus/project.entity.g.dart';\n"
                "import 'package:nodus/project.entity.g.dart';",
              ),
            ),
            contains('const ProjectDescriptor()'),
            contains('final inferredOwnerId = ownershipSource.ownerId;'),
            contains(
              "'ownerId': ProjectDependencyFields.ownerId.encode(inferredOwnerId)",
            ),
          ]),
        ),
      },
    );

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains(
              'create or replace function '
              'public.is_project_dependencies_reference(p_id uuid)',
            ),
            contains('public.is_projects_owner(entity.project_id)'),
            contains('public.is_projects_collaborator(entity.project_id)'),
            contains('public.is_projects_owner(entity.required_project_id)'),
            contains(
              'entity.owner_id = (select target.owner_id from '
              'public.projects target where target.id = entity.project_id)',
            ),
            predicate<String>(
              (sql) => _sqlPolicy(
                sql,
                'project_dependencies_select',
              ).contains('public.is_projects_'),
              'reads dependencies through the referenced project',
            ),
            predicate<String>(
              (sql) =>
                  changeRecipientsCase(sql, 'ProjectDependency').contains(
                    'user_id as user_id from public.project_members',
                  ) &&
                  changeRecipientsCase(
                    sql,
                    'ProjectDependency',
                  ).contains('exists (select 1 from public.projects'),
              'addresses dependencies to the referenced projects’ members',
            ),
            contains(
              "(current_operation -> 'patch' ->> 'ownerId')::uuid = "
              '(select target.owner_id from public.projects target where '
              "target.id = (current_operation -> 'patch' ->> 'projectId')::uuid)",
            ),
            contains(
              'create or replace function '
              'public.publish_projects_reference_access(',
            ),
            contains("changes.entity_type = 'ProjectDependency'"),
            contains(
              'cross join lateral (select (entity.owner_id = p_user_id or '
              '(case when entity.project_id = p_target_id then '
              'p_target_readable else exists (select 1 from public.projects '
              'access_project_id',
            ),
            contains(
              'case when dependent_access.readable then to_jsonb(entity) '
              "else jsonb_build_object('id', entity.id) end",
            ),
            contains('create trigger project_members_publish_reference_access'),
          ]),
        ),
      },
    );
  });

  test(
    'derives ownership from exactly-one targets and a referenced identity field',
    () async {
      const reviewSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/project.dart';
import 'package:nodus/project_member.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.insert, RlsPrincipal.reference),
    RlsGrant(RlsOperation.update, RlsPrincipal.participant),
  ],
  exclusiveFieldGroups: [
    ExclusiveFieldGroup([#projectId, #projectMemberId], allowNone: false),
  ],
)
abstract class Review implements OwnedBy<Review, Account> {
  @OwnerReference()
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Project>? projectId;

  @OwnerReference(targetField: #memberId)
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<ProjectMember>? projectMemberId;

  @AccessParticipant()
  abstract final LocalId<Account> reviewerId;
}
''';
      final sources = _sources(reviewSource, fileName: 'review.dart')
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/project.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Project implements OwnedBy<Project, Account> {}
'''
        ..['nodus|lib/project_member.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/project.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
  ],
)
abstract class ProjectMember implements OwnedBy<ProjectMember, Account> {
  @OwnerReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Project> projectId;

  @AccessParticipant()
  abstract final LocalId<Account> memberId;
}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains(
                'entity.owner_id = (select target.owner_id from '
                'public.projects target where target.id = entity.project_id)',
              ),
              contains(
                'entity.owner_id = (select target.member_id from '
                'public.project_members target where '
                'target.id = entity.project_member_id)',
              ),
              contains(
                '(public.is_projects_owner((current_operation -> '
                "'patch' ->> 'projectId')::uuid)) or",
              ),
            ]),
          ),
        },
      );

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/review.entity.g.dart': decodedMatches(
            allOf([
              contains('late final LocalId<Account> inferredOwnerId;'),
              contains('inferredOwnerId = ownershipSource.ownerId;'),
              contains('inferredOwnerId = ownershipSource.memberId;'),
            ]),
          ),
          'nodus|lib/project.entity.g.dart': decodedMatches(anything),
          'nodus|lib/project_member.entity.g.dart': decodedMatches(anything),
        },
      );
    },
  );

  test('guards actor-owned writes with referenced aggregate access', () async {
    const completionSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/habit.dart';

@Entity(
  cardinality: Cardinality.unbounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.reference),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
    RlsGrant(RlsOperation.delete, RlsPrincipal.owner),
  ],
  referenceAccessGuards: [
    RlsOperation.update,
    RlsOperation.delete,
  ],
)
abstract class HabitCompletion
    implements OwnedBy<HabitCompletion, Account>, SoftDeletable {
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Habit> habitId;

  abstract final String note;
}
''';
    final sources =
        _sources(completionSource, fileName: 'habit_completion.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}'
          ..['nodus|lib/habit.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Habit implements OwnedBy<Habit, Account> {}
''';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains(
              "if (current_operation -> 'patch') ? 'habitId' "
              'and jsonb_typeof',
            ),
            contains(
              "raise exception 'Referenced entity access denied' "
              "using errcode = '42501'",
            ),
            contains(
              'habit_completions_update on public.habit_completions '
              'for update to authenticated using '
              '(((select auth.uid()) = owner_id) and '
              '((public.is_habits_owner(habit_completions.habit_id))))',
            ),
            contains(
              'habit_completions_delete on public.habit_completions '
              'for delete to authenticated using '
              '(((select auth.uid()) = owner_id) and '
              '((public.is_habits_owner(habit_completions.habit_id))))',
            ),
            contains(
              'public.is_habit_completions_owner(p_id)) and '
              'public.is_habit_completions_reference(p_id)',
            ),
            contains(
              "public.is_habits_owner((current_operation -> 'patch' ->> "
              "'habitId')::uuid)",
            ),
          ]),
        ),
      },
    );
  });

  test('validates reference access write guards', () async {
    const cases = <(String, String)>[
      (
        'referenceAccessGuards: [RlsOperation.select],',
        'supports update and delete only',
      ),
      (
        'referenceAccessGuards: [RlsOperation.insert],',
        'create reference access is already inferred',
      ),
      (
        'referenceAccessGuards: [RlsOperation.update, RlsOperation.update],',
        'operations must be unique',
      ),
      (
        'referenceAccessGuards: [RlsOperation.update],',
        'requires at least one immutable @AccessReference',
      ),
    ];

    for (final (configuration, message) in cases) {
      final source =
          '''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: const [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
  ],
  $configuration
)
abstract class Item implements OwnedBy<Item, Account> {
  abstract final String name;
}

final class Account {}
''';
      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse);
      expect(result.errors.join('\n'), contains(message));
    }
  });

  test('rejects a reference guard for an ungranted write', () async {
    const source = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/parent.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [RlsGrant(RlsOperation.select, RlsPrincipal.reference)],
  referenceAccessGuards: [RlsOperation.update],
)
abstract class Item implements OwnedBy<Item, Account> {
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Parent> parentId;
}
''';
    final sources = _sources(source)
      ..['nodus|lib/parent.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Parent implements OwnedBy<Parent, Account> {}
'''
      ..['nodus|lib/account.dart'] = 'final class Account {}';
    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(result.errors.join('\n'), contains('Missing grants: update'));
  });

  test('derives target access through an active normalized relationship', () async {
    const linkSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';
import 'package:nodus/task.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class GoalTaskLink
    implements OwnedBy<GoalTaskLink, Account> {
  @OwnerReference()
  @AccessReference()
  @Reference(
    inverse: 'taskLinks',
    onDelete: ReferenceDeleteAction.cascade,
  )
  abstract final LocalId<Goal> goalId;

  @AccessTarget()
  @Reference(
    inverse: 'goalLinks',
    onDelete: ReferenceDeleteAction.cascade,
  )
  abstract final LocalId<Task> taskId;

  @Persisted(defaultValue: true)
  abstract final bool active;
}
''';
    final sources = _sources(linkSource, fileName: 'goal_task_link.dart')
      ..['nodus|lib/account.dart'] = 'final class Account {}'
      ..['nodus|lib/goal.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess(),
)
abstract class Goal implements OwnedBy<Goal, Account> {}
'''
      ..['nodus|lib/task.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  cardinality: Cardinality.unbounded,
  collaboration: CollaborationAccess(),
)
abstract class Task implements OwnedBy<Task, Account>, SoftDeletable {
  abstract final String title;
}
'''
      ..['nodus|lib/task_event.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/task.dart';

@Entity(
  cardinality: Cardinality.unbounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.reference),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
  ],
)
abstract class TaskEvent implements OwnedBy<TaskEvent, Account> {
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;
}
''';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains(
              'create or replace function '
              'public.is_tasks_relationship_select(p_id uuid)',
            ),
            contains(
              'create or replace function '
              'public.is_tasks_relationship_update(p_id uuid)',
            ),
            contains(
              'create or replace function '
              'public.is_tasks_relationship_delete(p_id uuid)',
            ),
            contains(
              'from public.goal_task_links access_path_0 where '
              'access_path_0.task_id = p_id and access_path_0.active',
            ),
            contains('access_goal_id.owner_id = auth.uid()'),
            contains(
              'member.goal_id = access_goal_id.id and '
              'member.user_id = auth.uid()',
            ),
            predicate<String>(
              (sql) =>
                  _sqlPolicy(sql, 'tasks_select').contains(
                    'tasks.id in (select public.tasks_relationship_select_ids())',
                  ) &&
                  ['update', 'delete'].every(
                    (operation) => _sqlPolicy(sql, 'tasks_$operation').contains(
                      'public.is_tasks_relationship_$operation(tasks.id)',
                    ),
                  ),
              'grants relationship access in the command policies',
            ),
            contains(
              'create or replace function '
              'public.publish_tasks_relationship_access(\n'
              '  p_target_id uuid,\n'
              '  p_user_id uuid\n'
              ') returns void\n'
              'language plpgsql\n'
              'security definer\n'
              "set search_path = ''\n"
              'set plan_cache_mode = force_generic_plan\n',
            ),
            predicate<String>((sql) {
              final policy = _sqlPolicy(sql, 'tasks_select');
              return policy.contains(
                    'using (((select auth.uid()) = owner_id) or ',
                  ) &&
                  policy.endsWith(
                    'or (tasks.id in (select '
                    'public.tasks_collaborator_ids())) or (tasks.id in '
                    '(select public.tasks_relationship_select_ids())));',
                  );
            }, 'checks the owner before probing memberships and relationships'),
            predicate<String>(
              (sql) =>
                  _sqlIdSetBody(sql, 'tasks_relationship_select_ids').contains(
                    'select access_path_0.task_id from public.goal_task_links '
                    'access_path_0 where access_path_0.active and '
                    'access_path_0.deleted_at is null and '
                    'access_path_0.task_id is not null and '
                    '(access_path_0.goal_id in (select '
                    'access_path_0_goal_id_owner.id from public.goals '
                    'access_path_0_goal_id_owner where '
                    'access_path_0_goal_id_owner.owner_id = '
                    '(select auth.uid()) union select '
                    'access_path_0_goal_id_collaborator_member.goal_id from '
                    'public.goal_members '
                    'access_path_0_goal_id_collaborator_member where '
                    'access_path_0_goal_id_collaborator_member.user_id = '
                    '(select auth.uid()) and '
                    'access_path_0_goal_id_collaborator_member.active))',
                  ) &&
                  _sqlIdSetBody(sql, 'goals_collaborator_ids').contains(
                    'select member.goal_id from public.goal_members member '
                    'where member.user_id = (select auth.uid()) and '
                    'member.active',
                  ),
              'lists the tasks of goals the caller owns or collaborates on',
            ),
            predicate<String>(
              (sql) =>
                  !RegExp(r'create policy tasks_select_[a-z]+ ').hasMatch(sql),
              'keeps one permissive policy per command',
            ),
            predicate<String>(
              (sql) => changeRecipientsCase(
                sql,
                'Task',
              ).contains('target_row.id = p_entity_id'),
              'addresses tasks to relationship audiences',
            ),
            predicate<String>(
              (sql) => _sqlPolicy(sql, 'task_events_select').contains(
                'task_events.task_id in (select '
                'public.tasks_relationship_select_ids())',
              ),
              'reads task events through the task relationship set',
            ),
            contains(
              "public.is_tasks_relationship_select((current_operation -> "
              "'patch' ->> 'taskId')::uuid)",
            ),
            contains(
              'create or replace function '
              'public.publish_tasks_relationship_access(',
            ),
            contains('create trigger goal_task_links_task_id_publish_access'),
            contains(
              'after insert or update of task_id, goal_id, active, '
              'deleted_at or delete',
            ),
            contains(
              "  if tg_op = 'UPDATE'\n"
              '     and row(old.task_id, old.goal_id, old.active, '
              'old.deleted_at) is not distinct from row(new.task_id, '
              'new.goal_id, new.active, new.deleted_at) then\n'
              '    return new;',
            ),
            contains(
              'for audience_user_id in select distinct candidate.user_id',
            ),
            contains(
              'perform public.publish_tasks_relationship_access(\n'
              '    entity.task_id, p_user_id',
            ),
            contains(
              "public.is_tasks_owner((current_operation -> 'patch' ->> 'taskId')::uuid)",
            ),
            contains(
              "public.is_tasks_collaborator((current_operation -> 'patch' ->> 'taskId')::uuid)",
            ),
          ]),
        ),
      },
    );

    final missingSource = Map<String, String>.from(sources)
      ..['nodus|lib/goal_task_link.dart'] = linkSource.replaceFirst(
        '  @AccessReference()\n',
        '',
      );
    final invalid = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      missingSource,
      rootPackage: 'nodus',
    );
    expect(invalid.succeeded, isFalse);
    expect(
      invalid.errors.join('\n'),
      contains(
        'declares @AccessTarget but has no @AccessReference or '
        '@AccessParticipant source',
      ),
    );
  });

  test('lets a relationship editor take an unrestricted transition', () async {
    final sources =
        _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';
import 'package:nodus/task.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class GoalTaskLink implements OwnedBy<GoalTaskLink, Account> {
  @OwnerReference()
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal> goalId;

  @AccessTarget()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;
}
''', fileName: 'goal_task_link.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}'
          ..['nodus|lib/goal.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Goal implements OwnedBy<Goal, Account> {}
'''
          ..['nodus|lib/task.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

enum TaskStatus { todo, done }

@Entity(cardinality: Cardinality.unbounded)
abstract class Task implements OwnedBy<Task, Account> {
  abstract final String title;

  @Persisted(
    defaultValue: TaskStatus.todo,
    transitions: [AllowedTransition(TaskStatus.todo, TaskStatus.done)],
  )
  abstract final TaskStatus status;

  @Action(values: [ActionValue(#status, TaskStatus.done)])
  Future<void> complete();
}
''';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          contains(
            "(current_row.status = 'todo' and (p_patch -> 'status' #>> '{}') "
            "= 'done' and (public.is_tasks_owner(p_id) or "
            'public.is_tasks_relationship_update(p_id)))',
          ),
        ),
      },
    );
  });

  group('relationship editors of a reviewed task', () {
    Future<void> expectSql(Map<String, String> sources, Matcher sql) =>
        testBuilder(
          inferredEntityGraphBuilder(BuilderOptions.empty),
          sources,
          rootPackage: 'nodus',
          outputs: {
            'nodus|lib/nodus.g.dart': decodedMatches(anything),
            'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
              anything,
            ),
            'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
            'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
              anything,
            ),
            'nodus|supabase/nodus/schema.sql': decodedMatches(sql),
          },
        );

    Future<String> generationErrors(Map<String, String> sources) async {
      final result = await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse);
      return result.errors.join('\n');
    }

    test('finish the task only while no accepted reviewer checks it', () async {
      await expectSql(
        _reviewedTaskSources(),
        allOf([
          contains(
            "(current_row.status = 'todo' and (p_patch -> 'status' #>> '{}') "
            "= 'done' and (public.is_tasks_owner(p_id) or "
            '(public.is_tasks_relationship_update(p_id) and not (exists '
            '(select 1 from public.reviews blocker where blocker.task_id = '
            "p_id and blocker.status in ('accepted') and "
            'blocker.deleted_at is null)))))',
          ),
          // Edges without a blocker keep the plain relationship grant.
          contains(
            "(current_row.status = 'done' and (p_patch -> 'status' #>> '{}') "
            "= 'todo' and (public.is_tasks_owner(p_id) or "
            'public.is_tasks_relationship_update(p_id)))',
          ),
        ]),
      );
    });

    test('only the task owner picks who checks it', () async {
      Matcher insertPolicyContains(String arm) => predicate<String>(
        (sql) => _sqlPolicy(sql, 'reviews_insert').contains(arm),
        'lets the review be inserted when $arm',
      );
      await expectSql(
        _reviewedTaskSources(referenceInsert: true),
        insertPolicyContains(
          '((public.is_tasks_owner(reviews.task_id) or '
          'public.is_tasks_relationship_update(reviews.task_id))) and '
          '((select auth.uid()) = reviews.reviewer_id)',
        ),
      );
      await expectSql(
        _reviewedTaskSources(referenceInsert: true, ownerWritesThrough: false),
        allOf([
          insertPolicyContains(
            '((false) and ((select auth.uid()) = reviews.reviewer_id))',
          ),
          isNot(contains('public.is_tasks_owner(reviews.task_id)')),
        ]),
      );
    });

    test('read the task\'s review and ask its reviewer for a check', () async {
      await expectSql(
        _reviewedTaskSources(),
        allOf([
          // Editors read the review through the task's update relationship.
          contains(
            'select exists (select 1 from public.reviews access_path_0 where '
            'access_path_0.id = p_id and access_path_0.task_id is not null '
            'and (exists (select 1 from public.goal_task_links '
            'access_path_0_editor_path_0 where '
            'access_path_0_editor_path_0.task_id = access_path_0.task_id',
          ),
          predicate<String>(
            (sql) => _sqlPolicy(sql, 'reviews_select').contains(
              'reviews.id in (select public.reviews_relationship_select_ids())',
            ),
            'reads the review through its relationship',
          ),
          // They act for its owner on the requests that inherit from it.
          predicate<String>(
            (sql) => _sqlPolicy(sql, 'review_requests_insert').contains(
              '((public.is_reviews_owner(review_requests.review_id) or '
              'public.is_reviews_participant(review_requests.review_id) or '
              'public.is_reviews_relationship_select('
              'review_requests.review_id)))',
            ),
            'asks for a check on behalf of the review',
          ),
          // A change of access to the task republishes its reviews.
          contains(
            '  perform public.publish_reviews_relationship_access(\n'
            '    dependent.id, p_user_id\n'
            '  )\n'
            '  from public.reviews dependent\n'
            '  where dependent.task_id = p_target_id;',
          ),
          // So does a change of the member's edit permission.
          contains(
            'after insert or update of status, deleted_at, can_edit\n'
            'on public.goal_members',
          ),
          // A revocation names the row without disclosing it.
          contains(
            'case when target_readable then to_jsonb(target_row) else '
            "jsonb_build_object('id', target_row.id) end",
          ),
        ]),
      );
    });

    test('ask the helper\'s reviewer once a helper joined, the owner\'s '
        'otherwise', () async {
      final sources =
          _reviewedTaskSources(
              blockedTransition:
                  'AllowedTransition(TaskStatus.todo, TaskStatus.done, '
                  'relationshipBlockedBy: [_helperChecked, _ownerChecked])',
            )
            ..['nodus|lib/helper.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/task.dart';

enum HelperStatus { invited, joined }

@Entity(cardinality: Cardinality.bounded)
abstract class Helper implements OwnedBy<Helper, Account> {
  @OwnerReference()
  @RelationshipEditorAccess()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;

  @Persisted(defaultValue: HelperStatus.invited)
  abstract final HelperStatus status;
}
'''
            ..['nodus|lib/helper_review.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/helper.dart';
import 'package:nodus/review.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class HelperReview implements OwnedBy<HelperReview, Account> {
  @RelationshipEditorAccess(targetField: #taskId, includeOwner: true)
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Helper> helperId;

  @Persisted(defaultValue: ReviewStatus.pending)
  abstract final ReviewStatus status;
}
''';
      sources['nodus|lib/task.dart'] = sources['nodus|lib/task.dart']!
          .replaceFirst(
            "import 'package:nodus/review.dart';",
            "import 'package:nodus/review.dart';\n"
                "import 'package:nodus/helper.dart';\n"
                "import 'package:nodus/helper_review.dart';\n\n"
                'const _joined = ActiveReferrer(Helper, #taskId, '
                'activeStates: [HelperStatus.joined]);\n'
                'const _helperChecked = ActiveReferrer(HelperReview, '
                '#helperId, activeStates: [ReviewStatus.accepted], '
                'through: _joined);\n'
                'const _ownerChecked = ActiveReferrer(Review, #taskId, '
                'activeStates: [ReviewStatus.accepted], unless: _joined);',
          );

      await expectSql(
        sources,
        allOf([
          contains(
            '(public.is_tasks_relationship_update(p_id) and not ('
            'exists (select 1 from public.helper_reviews blocker where '
            'blocker.helper_id in (select blocker_1.id from public.helpers '
            'blocker_1 where blocker_1.task_id = p_id and blocker_1.status '
            "in ('joined') and blocker_1.deleted_at is null) and "
            "blocker.status in ('accepted') and blocker.deleted_at is null) "
            'or (exists (select 1 from public.reviews blocker where '
            "blocker.task_id = p_id and blocker.status in ('accepted') and "
            'blocker.deleted_at is null) and not exists (select 1 from '
            'public.helpers blocker_1 where blocker_1.task_id = p_id and '
            "blocker_1.status in ('joined') and blocker_1.deleted_at is "
            'null))))',
          ),
          // Editors see who helps and the helper's review; so does the owner.
          predicate<String>(
            (sql) => _sqlPolicy(sql, 'helpers_select').contains(
              'helpers.id in (select public.helpers_relationship_select_ids())',
            ),
            'shows the helpers through the task relationship',
          ),
          contains(
            'access_path_0.helper_id is not null and ((select '
            'owner_row.owner_id from public.tasks owner_row where '
            'owner_row.id = (select bridge.task_id from public.helpers bridge '
            'where bridge.id = access_path_0.helper_id)) = auth.uid() or ',
          ),
          contains(
            '  from public.helper_reviews dependent\n'
            '  where dependent.helper_id in (select bridge.id from '
            'public.helpers bridge where bridge.task_id = p_target_id);',
          ),
        ]),
      );
    });

    test('reject a blocker on an edge that names its principals', () async {
      final errors = await generationErrors(
        _reviewedTaskSources(
          blockedTransition:
              'AllowedTransition(TaskStatus.todo, TaskStatus.done, '
              'by: [RlsPrincipal.owner], relationshipBlockedBy: [_checked])',
        ),
      );

      expect(errors, contains('must leave `by` empty'));
    });

    test('reject a blocker no relationship could trip', () async {
      final errors = await generationErrors(
        _reviewedTaskSources(withGoalLink: false, editorAccess: false),
      );

      expect(
        errors,
        contains(
          'declares `relationshipBlockedBy`, but no @AccessTarget in the '
          'graph grants relationship update access on `Task`.',
        ),
      );
    });

    test('reject editor access without a relationship editor', () async {
      final errors = await generationErrors(
        _reviewedTaskSources(withGoalLink: false, blockedTransition: null),
      );

      expect(
        errors,
        contains(
          '@RelationshipEditorAccess on `Review.taskId` requires a '
          'non-Component entity whose `Task` gains relationship update access',
        ),
      );
    });

    test('share their access with the task\'s steps at any depth', () async {
      final sources = _reviewedTaskSources(blockedTransition: null)
        ..['nodus|lib/task.dart'] = _steppedTaskSource();

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains(
                'create or replace function public.tasks_lineage(p_id uuid)\n'
                'returns setof uuid language sql stable security definer rows 4',
              ),
              contains('where lineage.depth < 64'),
              contains(
                'select exists (select 1 from public.goal_task_links '
                'access_path_0 where access_path_0.task_id in (select '
                'public.tasks_lineage(p_id))',
              ),
              // A change of access to a task reaches its steps.
              contains(
                '  perform public.publish_tasks_relationship_access(\n'
                '    child.id, p_user_id\n'
                '  )\n'
                '  from public.tasks child\n'
                '  where child.parent_task_id = p_target_id;',
              ),
              // Moving a step republishes it to its old and new audiences.
              contains(
                'create trigger tasks_parent_task_id_publish_access\n'
                'after update of parent_task_id\n'
                'on public.tasks',
              ),
              // A step whose owner leaves follows the owner of its parent.
              contains(
                "-- Task sharing its ancestors' access follows the owner of "
                'its parent parentTaskId.',
              ),
            ]),
          ),
        },
      );
    });

    test('remove steps owned by someone else, as the server authorizes '
        'them through the shared access', () async {
      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(_steppedTaskSource(), fileName: 'task.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}',
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/task.entity.g.dart': decodedMatches(
            allOf([
              contains('Future<EntityBulkMutationResult> removeHierarchy('),
              isNot(contains('if (entity.ownerId != _ownerId) return false;')),
            ]),
          ),
        },
      );
    });

    test('reject inherited access outside a hierarchy', () async {
      final errors = await generationErrors(
        _reviewedTaskSources(blockedTransition: null)
          ..['nodus|lib/task.dart'] = _steppedTaskSource(hierarchy: false),
      );

      expect(errors, contains('(inheritsAccess: true) requires hierarchy'));
    });

    test('reject inherited access no relationship grants', () async {
      final errors = await generationErrors(
        _sources(_steppedTaskSource(), fileName: 'task.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}',
      );

      expect(
        errors,
        contains(
          '`Task.parentTaskId` inherits access, but no @AccessTarget in the '
          'graph grants relationship access on `Task`.',
        ),
      );
    });

    test('share a goal\'s collaborators with its subgoals at any depth', () async {
      final sources = _reviewedTaskSources(blockedTransition: null)
        ..['nodus|lib/goal.dart'] = _nestedGoalSource();

      await expectSql(
        sources,
        allOf([
          contains(
            'create or replace function public.goals_lineage(p_id uuid)\n'
            'returns setof uuid language sql stable security definer',
          ),
          // Accepted members of an ancestor collaborate, with the edit
          // permission they hold there; an invitation reveals its own row.
          predicate<String>(
            (sql) => _sqlFunctionBody(sql, 'public.is_goals_editor(p_id uuid)')
                .contains(
                  'where member.goal_id in (select public.goals_lineage(p_id))\n'
                  '      and member.member_id = auth.uid()\n'
                  "      and member.status = 'accepted'\n"
                  '      and member.can_edit',
                ),
            'editor check spans the lineage',
          ),
          // The owner of an ancestor edits what its members add below it.
          contains(
            'create or replace function public.goals_ancestor_owners(p_id uuid)\n'
            'returns setof uuid language sql stable security definer rows 1\n'
            "set search_path = '' as \$\$\n"
            '  select distinct ancestor.owner_id\n'
            '  from public.goals node\n'
            '  join public.goals ancestor\n'
            '    on ancestor.id in (select public.goals_lineage(node.id))\n'
            '  where node.id = p_id\n'
            '    and ancestor.owner_id <> node.owner_id;',
          ),
          for (final check in ['viewer', 'collaborator', 'editor'])
            predicate<String>(
              (sql) =>
                  _sqlFunctionBody(
                    sql,
                    'public.is_goals_$check(p_id uuid)',
                  ).contains(
                    ')\n    or auth.uid() in '
                    '(select public.goals_ancestor_owners(p_id))',
                  ),
              '$check check spans the owners above a goal',
            ),
          predicate<String>(
            (sql) => _sqlIdSetBody(sql, 'goals_collaborator_ids').contains(
              'where membership_owned.owner_id = '
              '(select auth.uid()) and membership_child.owner_id <> '
              '(select auth.uid())',
            ),
            'the access set holds what others own under an owned goal',
          ),
          predicate<String>(
            (sql) => _sqlFunctionBody(sql, 'public.is_goals_viewer(p_id uuid)')
                .contains(
                  "and (member.status = 'accepted' or (member.goal_id = p_id "
                  "and member.status in ('accepted', 'pending')))",
                ),
            'an invitation is readable only on its own goal',
          ),
          // Work linked into a subgoal follows the members of its ancestors.
          contains(
            'exists (select 1 from public.goal_members member where '
            'member.goal_id in (select public.goals_lineage(access_goal_id.id)) '
            'and member.member_id = auth.uid()',
          ),
          // A change of membership publishes the whole subtree.
          contains(
            '  perform public.publish_goals_collaboration_access(child.id, '
            'p_user_id)\n'
            '  from public.goals child\n'
            '  where child.parent_goal_id = p_target_id;',
          ),
          contains(
            '  if was_active is distinct from is_active or was_editor is '
            'distinct from is_editor then\n'
            '    perform public.publish_goals_collaboration_access(\n'
            '      new.goal_id,\n'
            '      new.member_id\n'
            '    );',
          ),
          // Moving a subgoal publishes it to its old and new collaborators.
          contains(
            "        select public.goals_lineage(old.parent_goal_id)\n"
            '        union\n'
            '        select public.goals_lineage(new.parent_goal_id)',
          ),
          contains(
            '    select ancestor.owner_id\n'
            '    from public.goals ancestor\n',
          ),
          contains(
            'create trigger goals_parent_goal_id_publish_collaboration\n'
            'after update of parent_goal_id\n'
            'on public.goals',
          ),
          // A retiring owner's tree passes with its root.
          contains(
            '    order by (select count(*) from public.goals_lineage(root.id))\n'
            '  loop\n'
            '    continue when exists (',
          ),
          contains(
            "-- Goal sharing its ancestors' access follows the owner of its "
            'parent parentGoalId.',
          ),
        ]),
      );
    });

    for (final (ordered, moved, parent) in [
      (false, 'p_id', "(p_patch ->> 'parentGoalId')::uuid"),
      (
        true,
        "(current_operation ->> 'entityId')::uuid",
        "(current_operation -> 'patch' -> 'targetScope' ->> "
            "'parentGoalId')::uuid",
      ),
    ]) {
      test(
        'keep a collaborator from taking the '
        '${ordered ? 'ordered ' : ''}goal of someone else under their own',
        () async {
          final sources = _reviewedTaskSources(blockedTransition: null)
            ..['nodus|lib/goal.dart'] = _nestedGoalSource(
              ordered: ordered,
              reparent: true,
            );
          final owner =
              '(select current_owner.owner_id from public.goals current_owner '
              'where current_owner.id = $moved)';

          await expectSql(
            sources,
            contains(
              'and ($owner = auth.uid() or not exists (select 1 from '
              'public.goals above where above.id in (select '
              'public.goals_lineage($parent)) and above.owner_id <> $owner and '
              'above.owner_id not in (select '
              'public.goals_ancestor_owners($moved)))))',
            ),
          );
        },
      );
    }

    test('reject inherited collaboration outside a hierarchy', () async {
      final errors = await generationErrors(
        _reviewedTaskSources(blockedTransition: null)
          ..['nodus|lib/goal.dart'] = _nestedGoalSource(hierarchy: false),
      );

      expect(
        errors,
        contains('(inheritsCollaboration: true) requires hierarchy'),
      );
    });

    test(
      'reject inherited collaboration without workflow collaboration',
      () async {
        final errors = await generationErrors(
          _reviewedTaskSources(blockedTransition: null)
            ..['nodus|lib/goal.dart'] = _nestedGoalSource(collaboration: false),
        );

        expect(
          errors,
          contains(
            '`Goal.parentGoalId` inherits collaboration, but `Goal` declares no '
            'workflow CollaborationAccess.',
          ),
        );
      },
    );

    test('reject a cycle through the editors\' read access', () async {
      final sources = _reviewedTaskSources()
        ..['nodus|lib/review_task_link.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/review.dart';
import 'package:nodus/task.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class ReviewTaskLink implements OwnedBy<ReviewTaskLink, Account> {
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Review> reviewId;

  @AccessTarget()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;
}
''';

      final errors = await generationErrors(sources);

      expect(
        errors,
        allOf([
          contains('Relationship-derived access graph is cyclic:'),
          contains('Review'),
          contains('Task'),
        ]),
      );
    });

    test('share a linked goal with the own readers of the goal linking it, '
        'one link away', () async {
      final sources = _reviewedTaskSources(blockedTransition: null)
        ..['nodus|lib/goal.dart'] = _nestedGoalSource()
        ..['nodus|lib/goal_step.dart'] = _goalStepSource();

      const ownReaders =
          '_goal_id_readers.owner_id = auth.uid() or (exists (select 1 from '
          'public.goal_members member where member.goal_id in (select '
          'public.goals_lineage(access_path_0_goal_id_readers.id)) and '
          "member.member_id = auth.uid() and member.status = 'accepted' and "
          'member.deleted_at is null) or auth.uid() in (select '
          'public.goals_ancestor_owners(access_path_0_goal_id_readers.id)))';
      await expectSql(
        sources,
        allOf([
          // The linking goal's owner and accepted collaborators read the
          // step; the check names the link once and never calls itself.
          predicate<String>((sql) {
            final body = _sqlFunctionBody(
              sql,
              'public.is_goals_relationship_select(p_id uuid)',
            );
            return body.contains(
                  'from public.goal_steps access_path_0 where '
                  'access_path_0.step_id = p_id and access_path_0.active',
                ) &&
                body.contains(ownReaders) &&
                'public.goal_steps'.allMatches(body).length == 1 &&
                '_relationship_select'.allMatches(body).length == 1;
          }, 'step access stops at the linking goal\'s own readers'),
          // A link change publishes the step to those readers alone.
          predicate<String>((sql) {
            final body = _sqlFunctionBody(
              sql,
              'public.publish_goal_steps_step_id_access()\nreturns trigger',
            );
            return body.contains(
                  'perform public.publish_goals_relationship_access(\n'
                  '        old.step_id,\n'
                  '        audience_user_id',
                ) &&
                body.contains(
                  'perform public.publish_goals_relationship_access(\n'
                  '        new.step_id,\n'
                  '        audience_user_id',
                ) &&
                !body.contains('public.goal_steps');
          }, 'a link change publishes its step to the own readers'),
          // A change of access through a relationship republishes the goal's
          // links, not the steps they lead to.
          predicate<String>((sql) {
            final relationship = _sqlFunctionBody(
              sql,
              'public.publish_goals_relationship_access(\n  p_target_id uuid',
            );
            final reference = _sqlFunctionBody(
              sql,
              'public.publish_goals_reference_access(\n  p_target_id uuid',
            );
            return relationship.contains(
                  'perform public.publish_goals_reference_access(',
                ) &&
                'publish_goals_relationship_access'
                        .allMatches(relationship)
                        .length ==
                    1 &&
                reference.contains("'GoalStep'") &&
                !reference.contains('publish_goals_relationship_access');
          }, 'relationship access passes through no further link'),
          // A change of membership publishes the steps of every goal it
          // reaches.
          predicate<String>(
            (sql) =>
                _sqlFunctionBody(
                  sql,
                  'public.publish_goals_collaboration_access(\n'
                  '  p_target_id uuid',
                ).contains(
                  '  perform public.publish_goals_relationship_access(\n'
                  '    link.step_id, p_user_id\n'
                  '  )\n'
                  '  from public.goal_steps link\n'
                  '  where link.goal_id = p_target_id and link.active',
                ),
            'a membership change publishes the linked steps',
          ),
          // A step read through a link stays its owner's.
          isNot(contains('Goal shared through GoalStep')),
        ]),
      );
    });

    test('publish linked goals to a new member under every kind of '
        'collaboration', () async {
      // Accepted members alone.
      await expectSql(
        _reviewedTaskSources(blockedTransition: null)
          ..['nodus|lib/goal_step.dart'] = _goalStepSource(),
        predicate<String>((sql) {
          final body = _sqlFunctionBody(
            sql,
            'public.publish_goal_members_access()\nreturns trigger',
          );
          return body.contains(
                '  perform public.publish_goals_reference_access(\n'
                '    new.goal_id,\n'
                '    new.member_id,\n'
                '    exists (select 1 from public.goals shared_target where '
                'shared_target.id = new.goal_id and '
                '(shared_target.owner_id = new.member_id or ',
              ) &&
              body.contains(
                '  );\n'
                '  perform public.publish_goals_relationship_access(\n'
                '    link.step_id, new.member_id\n'
                '  )\n'
                '  from public.goal_steps link\n'
                '  where link.goal_id = new.goal_id and link.active',
              );
        }, 'an accepted member is sent the linked goals'),
      );
      // Invited members read the goal they are invited to, and nothing it
      // links to.
      await expectSql(
        _reviewedTaskSources(blockedTransition: null)
          ..['nodus|lib/goal.dart'] = _invitingGoalSource
          ..['nodus|lib/goal_step.dart'] = _goalStepSource(),
        predicate<String>((sql) {
          final body = _sqlFunctionBody(
            sql,
            'public.publish_goal_members_access()\nreturns trigger',
          );
          return body.contains(
                '  if was_active is distinct from is_active or was_editor is '
                'distinct from is_editor then\n'
                '    perform public.publish_goals_reference_access(\n'
                '      new.goal_id,\n'
                '      new.member_id,\n'
                '      exists (select 1 from public.goals shared_target where '
                'shared_target.id = new.goal_id and '
                '(shared_target.owner_id = new.member_id or ',
              ) &&
              // An invitation reads the goal alone.
              !body.contains("member.status in ('pending', 'accepted')") &&
              body.contains(
                '    );\n'
                '    perform public.publish_goals_relationship_access(\n'
                '      link.step_id, new.member_id\n'
                '    )\n'
                '    from public.goal_steps link\n'
                '    where link.goal_id = new.goal_id and link.active',
              );
        }, 'only a change of accepted membership sends the linked goals'),
      );
      // Collaborators the owner names directly.
      await expectSql(
        _sources(_sharedProjectSource, fileName: 'project.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}'
          ..['nodus|lib/project_step.dart'] = _projectStepSource,
        predicate<String>((sql) {
          final body = _sqlFunctionBody(
            sql,
            'public.publish_project_members_reference_access()\n'
            'returns trigger',
          );
          return body.contains(
                '  perform public.publish_projects_reference_access(\n'
                '    target_id,\n'
                '    user_id,\n'
                '    exists (select 1 from public.projects shared_target where '
                'shared_target.id = '
                'publish_project_members_reference_access.target_id and '
                '(shared_target.owner_id = '
                'publish_project_members_reference_access.user_id or ',
              ) &&
              body.contains(
                '  );\n'
                '  perform public.publish_projects_relationship_access(\n'
                '    link.step_id, user_id\n'
                '  )\n'
                '  from public.project_steps link\n'
                '  where link.project_id = target_id and link.active',
              );
        }, 'a named collaborator is sent the linked projects'),
      );
    });

    test(
      'reject a same-entity access target without a no-cycle rule',
      () async {
        final errors = await generationErrors(
          _reviewedTaskSources(blockedTransition: null)
            ..['nodus|lib/goal.dart'] = _nestedGoalSource()
            ..['nodus|lib/goal_step.dart'] = _goalStepSource(acyclic: false),
        );

        expect(
          errors,
          contains(
            'Relationship-derived access graph is cyclic: Goal -> Goal.',
          ),
        );
      },
    );

    test('reject a same-entity access target on a link that is never '
        'inactive', () async {
      final errors = await generationErrors(
        _reviewedTaskSources(blockedTransition: null)
          ..['nodus|lib/goal.dart'] = _nestedGoalSource()
          ..['nodus|lib/goal_step.dart'] = _goalStepSource(activatable: false),
      );

      expect(
        errors,
        contains('Relationship-derived access graph is cyclic: Goal -> Goal.'),
      );
    });

    test('reject writing through a same-entity access target', () async {
      final errors = await generationErrors(
        _reviewedTaskSources(blockedTransition: null)
          ..['nodus|lib/goal.dart'] = _nestedGoalSource()
          ..['nodus|lib/goal_step.dart'] = _goalStepSource(
            accessTarget: '@AccessTarget()',
          ),
      );

      expect(
        errors,
        contains(
          '`GoalStep.stepId` shares a `Goal` with the readers of another '
          '`Goal`, which grants reading only. Declare '
          '`@AccessTarget(operations: [RlsOperation.select])`.',
        ),
      );
    });
  });

  test(
    'derives workflow target access from a finite participant audience',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/project.dart';

enum ReviewStatus { pending, accepted, declined, revoked }

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.insert, RlsPrincipal.reference),
    RlsGrant(RlsOperation.update, RlsPrincipal.participant),
  ],
)
abstract class Review implements OwnedBy<Review, Account> {
  @OwnerReference()
  @AccessTarget(
    operations: [RlsOperation.select],
    activeStates: [ReviewStatus.pending, ReviewStatus.accepted],
  )
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Project> projectId;

  @AccessParticipant()
  abstract final LocalId<Account> reviewerId;

  @Persisted(
    defaultValue: ReviewStatus.pending,
    transitions: [
      AllowedTransition(
        ReviewStatus.pending,
        ReviewStatus.accepted,
        by: [RlsPrincipal.participant],
      ),
    ],
  )
  abstract final ReviewStatus status;

  @Action(values: [ActionValue(#status, ReviewStatus.accepted)])
  Future<void> accept();
}
''';
      final sources = _sources(source, fileName: 'review.dart')
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/project.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Project implements OwnedBy<Project, Account> {}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains('access_path_0.reviewer_id = auth.uid()'),
              contains("access_path_0.status in ('pending', 'accepted')"),
              contains('select new.reviewer_id as user_id'),
              contains('(select auth.uid()) = reviews.reviewer_id'),
              contains(
                "(select auth.uid()) = (current_operation -> 'patch' ->> "
                "'reviewerId')::uuid",
              ),
              contains(
                'after insert or update of project_id, reviewer_id, status',
              ),
              contains(
                "public.is_projects_owner((current_operation -> 'patch' ->> "
                "'projectId')::uuid)",
              ),
            ]),
          ),
        },
      );
    },
  );

  test(
    'propagates relationship access through an acyclic entity chain',
    () async {
      final sources =
          _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';
import 'package:nodus/task.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class GoalTaskLink implements OwnedBy<GoalTaskLink, Account> {
  @OwnerReference()
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal> goalId;

  @AccessTarget()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;

  @Persisted(defaultValue: true)
  abstract final bool active;
}
''', fileName: 'goal_task_link.dart')
            ..['nodus|lib/account.dart'] = 'final class Account {}'
            ..['nodus|lib/goal.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess(),
)
abstract class Goal implements OwnedBy<Goal, Account> {}
'''
            ..['nodus|lib/task.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Task implements OwnedBy<Task, Account> {}
'''
            ..['nodus|lib/note.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {}
'''
            ..['nodus|lib/note_task_link.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/note.dart';
import 'package:nodus/task.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class NoteTaskLink implements OwnedBy<NoteTaskLink, Account> {
  @OwnerReference()
  @AccessTarget(operations: [RlsOperation.select, RlsOperation.update])
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Note> noteId;

  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;

  @Persisted(defaultValue: true)
  abstract final bool active;
}
'''
            ..['nodus|lib/note_event.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/note.dart';

@Entity(
  cardinality: Cardinality.unbounded,
  grants: [RlsGrant(RlsOperation.select, RlsPrincipal.reference)],
)
abstract class NoteEvent implements OwnedBy<NoteEvent, Account> {
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Note> noteId;
}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            matches(
              RegExp(
                r"backendForEntity\('Note'\),[^;]*"
                r'relationshipAccessOperations: const \{RlsOperation\.update\}',
              ),
            ),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains(
                'create or replace function '
                'public.is_notes_relationship_select(p_id uuid)',
              ),
              contains(
                'grant execute on function '
                'public.is_notes_relationship_select(uuid) to authenticated',
              ),
              contains(
                'perform public.publish_tasks_reference_access(\n'
                '    p_target_id,\n'
                '    p_user_id,\n'
                '    target_readable',
              ),
              contains(
                'perform public.publish_notes_reference_access(\n'
                '    p_target_id,\n'
                '    p_user_id,\n'
                '    target_readable',
              ),
              predicate<String>(
                (sql) =>
                    RegExp(r'(?:from|join) public\.[a-z0-9_]+ ([a-z0-9_]+)')
                        .allMatches(sql)
                        .every((match) => match.group(1)!.length <= 63),
                'keeps every generated PostgreSQL alias within 63 bytes',
              ),
              // An event reads as its note does, which the caller knows.
              contains(
                'cross join lateral (select (p_target_readable) as readable)',
              ),
              contains('.task_id = new.task_id'),
              isNot(
                contains(
                  'audience_note_task_links_1_path_1_goal_task_links_source_1_member',
                ),
              ),
            ]),
          ),
        },
      );
    },
  );

  test('derives access through an immutable referenced bridge field', () async {
    final sources =
        _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/task_member.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
  ],
)
abstract class Review implements OwnedBy<Review, Account> {
  @OwnerReference(targetField: #memberId)
  @AccessTarget(
    operations: [RlsOperation.select],
    targetField: #taskId,
  )
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<TaskMember> taskMemberId;

  @AccessParticipant()
  abstract final LocalId<Account> reviewerId;
}
''', fileName: 'review.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}'
          ..['nodus|lib/task.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Task implements OwnedBy<Task, Account> {}
'''
          ..['nodus|lib/task_member.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/task.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
  ],
)
abstract class TaskMember implements OwnedBy<TaskMember, Account> {
  @OwnerReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;

  @AccessParticipant()
  abstract final LocalId<Account> memberId;
}
''';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains(
              'create or replace function '
              'public.is_task_members_relationship_select(p_id uuid)',
            ),
            contains('access_path_0.task_member_id = p_id'),
            contains(
              'create or replace function '
              'public.is_tasks_relationship_select(p_id uuid)',
            ),
            contains('from public.task_members access_bridge'),
            contains('access_bridge.task_id = p_id'),
            contains(
              'perform public.publish_task_members_relationship_access(',
            ),
            contains('perform public.publish_tasks_relationship_access('),
          ]),
        ),
      },
    );
  });

  test('rejects cycles in relationship-derived access', () async {
    final sources =
        _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/document.dart';
import 'package:nodus/project.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class ProjectDocumentLink
    implements OwnedBy<ProjectDocumentLink, Account> {
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Project> projectId;

  @AccessTarget()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Document> documentId;
}
''', fileName: 'project_document_link.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}'
          ..['nodus|lib/project.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Project implements OwnedBy<Project, Account> {}
'''
          ..['nodus|lib/document.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Document implements OwnedBy<Document, Account> {}
'''
          ..['nodus|lib/document_project_link.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/document.dart';
import 'package:nodus/project.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class DocumentProjectLink
    implements OwnedBy<DocumentProjectLink, Account> {
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Document> documentId;

  @AccessTarget()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Project> projectId;
}
''';

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      allOf([
        contains('Relationship-derived access graph is cyclic:'),
        contains('Project'),
        contains('Document'),
      ]),
    );
  });

  test(
    'derives relationship ownership from its access target independently',
    () async {
      const linkSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/note.dart';
import 'package:nodus/task.dart';

@Entity(
  cardinality: Cardinality.unbounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.reference),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.reference),
  ],
)
abstract class NoteTaskLink implements OwnedBy<NoteTaskLink, Account> {
  @OwnerReference()
  @AccessTarget(operations: [RlsOperation.select, RlsOperation.update])
  @Reference(
    inverse: 'taskLinks',
    onDelete: ReferenceDeleteAction.cascade,
  )
  abstract final LocalId<Note> noteId;

  @AccessReference()
  @Reference(
    inverse: 'noteLinks',
    onDelete: ReferenceDeleteAction.cascade,
  )
  abstract final LocalId<Task> taskId;

  @Persisted(defaultValue: true)
  abstract final bool active;
}
''';
      final sources = _sources(linkSource, fileName: 'note_task_link.dart')
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/note.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {}
'''
        ..['nodus|lib/task.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess(),
)
abstract class Task implements OwnedBy<Task, Account> {}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains(
                'owner_id = (select ownership_target.owner_id from '
                'public.notes ownership_target where ownership_target.id = '
                'entity.note_id)',
              ),
              contains('is_notes_relationship_select'),
              contains('is_notes_relationship_update'),
              contains('access_path_0.task_id'),
            ]),
          ),
        },
      );
    },
  );

  test(
    'infers OR authorization for exactly-one reference alternatives',
    () async {
      const reviewSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';
import 'package:nodus/habit.dart';

@Entity(
  cardinality: Cardinality.bounded,
  exclusiveFieldGroups: [
    ExclusiveFieldGroup([#goalId, #habitId], allowNone: false),
  ],
)
abstract class Review implements OwnedBy<Review, Account> {
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal>? goalId;

  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Habit>? habitId;
}
''';
      final sources = _sources(reviewSource, fileName: 'review.dart')
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/goal.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Goal implements OwnedBy<Goal, Account> {}
'''
        ..['nodus|lib/habit.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Habit implements OwnedBy<Habit, Account> {}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains(
                '(public.is_goals_owner(entity.goal_id)) or '
                '(public.is_habits_owner(entity.habit_id))',
              ),
              predicate<String>(
                (sql) =>
                    changeRecipientsCase(
                      sql,
                      'Review',
                    ).contains('owner_id as user_id from public.goals') &&
                    changeRecipientsCase(
                      sql,
                      'Review',
                    ).contains('owner_id as user_id from public.habits'),
                'addresses reviews to either referenced owner',
              ),
            ]),
          ),
        },
      );
    },
  );

  test(
    'rejects nullable access references without an exactly-one group',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Review implements OwnedBy<Review, Account> {
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal>? goalId;
}
''';
      final sources = _sources(source, fileName: 'review.dart')
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/goal.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Goal implements OwnedBy<Goal, Account> {}
''';

      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse);
      expect(
        result.errors.join('\n'),
        contains(
          'must belong to an exactly-one ExclusiveFieldGroup containing only '
          'access references',
        ),
      );
    },
  );

  test('rejects access metadata on a non-reference field', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  @AccessReference()
  abstract final String projectId;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('@AccessReference requires an immutable @Reference'),
    );
  });

  test('rejects transition actors without matching update grants', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
  ],
)
abstract class Invitation implements OwnedBy<Invitation, Account> {
  @Persisted(defaultValue: InvitationStatus.pending, transitions: [
    AllowedTransition(
      InvitationStatus.pending,
      InvitationStatus.accepted,
      by: [RlsPrincipal.participant],
    ),
  ])
  abstract final InvitationStatus status;

  @Action(values: [ActionValue(#status, InvitationStatus.accepted)])
  Future<void> accept();
}

final class Account {}
enum InvitationStatus { pending, accepted }
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('without a matching update RLS grant'),
    );
  });

  test(
    'accepts field-specific update principals with matching grants',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.participant),
  ],
)
abstract class Friendship implements OwnedBy<Friendship, Account> {
  @AccessParticipant()
  abstract final LocalId<Account> friendId;

  @Persisted(updateBy: [RlsPrincipal.owner])
  abstract final bool ownerShares;

  @Action()
  Future<void> configure({required bool ownerShares});
}

final class Account {}
''';

      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isTrue, reason: result.errors.join('\n'));
    },
  );

  test('rejects field update principals without matching grants', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Friendship implements OwnedBy<Friendship, Account> {
  @Persisted(updateBy: [RlsPrincipal.participant])
  abstract final bool ownerShares;

  @Action()
  Future<void> configure({required bool ownerShares});
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('without a matching update RLS grant'),
    );
  });

  test('infers an update grant for an ordinary draft field', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Friendship implements OwnedBy<Friendship, Account> {
  @Persisted(updateBy: [RlsPrincipal.owner])
  abstract final bool ownerShares;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isTrue);
  });

  test('requires a single inferred initial state for transitions', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Invitation implements OwnedBy<Invitation, Account> {
  @Persisted(transitions: [
    AllowedTransition(InvitationStatus.pending, InvitationStatus.accepted),
  ])
  abstract final InvitationStatus status;
}

final class Account {}
enum InvitationStatus { pending, accepted }
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('must declare its single initial state'),
    );
  });

  test('rejects malformed enum transition graphs', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Invitation implements OwnedBy<Invitation, Account> {
  @Persisted(transitions: [
    AllowedTransition(InvitationStatus.pending, InvitationStatus.pending),
  ])
  final InvitationStatus status = InvitationStatus.pending;
}

final class Account {}
enum InvitationStatus { pending, accepted }
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(result.errors.join('\n'), contains('cannot declare a no-op'));
  });

  test('rejects transitions on non-enum fields', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Invitation implements OwnedBy<Invitation, Account> {
  @Persisted(transitions: [AllowedTransition('pending', 'accepted')])
  abstract final String status;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(result.errors.join('\n'), contains('require a non-null enum field'));
  });

  test('rejects read-only transitions without a generated action', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Invitation implements OwnedBy<Invitation, Account> {
  @Persisted(
    defaultValue: InvitationStatus.pending,
    transitions: [
      AllowedTransition(InvitationStatus.pending, InvitationStatus.accepted),
    ],
  )
  abstract final InvitationStatus status;
}

final class Account {}
enum InvitationStatus { pending, accepted }
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('must be mutable or targeted by an Action'),
    );
  });

  test('rejects transition values from a different enum type', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Invitation implements OwnedBy<Invitation, Account> {
  @Persisted(transitions: [
    AllowedTransition(OtherStatus.pending, InvitationStatus.accepted),
  ])
  final InvitationStatus status = InvitationStatus.pending;
}

final class Account {}
enum InvitationStatus { pending, accepted }
enum OtherStatus { pending, accepted }
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('must use values from `InvitationStatus`'),
    );
  });

  test('rejects participant grants without a participant field', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
  ],
)
abstract class Invitation implements OwnedBy<Invitation, Account> {}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('requires at least one immutable @AccessParticipant'),
    );
  });

  test('rejects participant fields without a participant grant', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Invitation implements OwnedBy<Invitation, Account> {
  @AccessParticipant()
  abstract final LocalId<Account> inviteeId;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('has no effect without a participant RLS grant'),
    );
  });

  test('rejects participant inserts under owner-scoped creation', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.participant),
  ],
)
abstract class Invitation implements OwnedBy<Invitation, Account> {
  @AccessParticipant()
  abstract final LocalId<Account> inviteeId;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Participant inserts are not supported'),
    );
  });

  test('rejects mutable or incorrectly typed participant fields', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
  ],
)
abstract class Invitation implements OwnedBy<Invitation, Account> {
  @AccessParticipant()
  abstract final LocalId<OtherAccount> inviteeId;
}

final class Account {}
final class OtherAccount {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('@AccessParticipant requires LocalId<Account>'),
    );
  });

  test('rejects a non-nominal OwnedBy self type', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Account, Account> {}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('must use the declaring entity as its exact Self type'),
    );
  });

  test('infers field sync commands as delete operations', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  @SyncCommand(
    targetField: 'deletedAt',
    value: SyncCommandValue.clockNow,
  )
  Future<void> withdraw();
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('Future<void> withdraw()'),
            contains('operation: SyncMutationOperation.delete'),
            contains('final commandValue = _clock.nowUtc()'),
            isNot(contains('RlsOperation.update')),
          ]),
        ),
      },
    );
  });

  test('generates a reversible conventional tombstone lifecycle', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('Future<void> remove()'),
            contains('Future<void> restore()'),
            contains('if (oldValue != null) return Future.value();'),
            contains('if (oldValue == null) return Future.value();'),
            contains('const DateTime? commandValue = null;'),
            predicate<String>(
              (output) =>
                  'operation: SyncMutationOperation.delete'
                      .allMatches(output)
                      .length ==
                  2,
              'uses ordered delete-authorized operations for remove and restore',
            ),
          ]),
        ),
      },
    );
  });

  test('supports an explicit clear-valued tombstone command', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  @SyncCommand(targetField: 'deletedAt', value: SyncCommandValue.clear)
  Future<void> recover();
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('Future<void> recover()'),
            contains('const DateTime? commandValue = null;'),
            contains('operation: SyncMutationOperation.delete'),
          ]),
        ),
      },
    );
  });

  test('rejects clear-valued commands for non-null fields', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, SoftDeletable {
  abstract final String state;

  @SyncCommand(targetField: 'state', value: SyncCommandValue.clear)
  Future<void> clearState();
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('must declare no parameters and target a nullable field'),
    );
  });

  test('rejects malformed clock-valued commands at generation time', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  @SyncCommand(
    targetField: 'deletedAt',
    value: SyncCommandValue.clockNow,
  )
  Future<void> removeAt(DateTime now);
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('must declare no parameters and target a timestamp field'),
    );
  });

  test('rejects command signatures the generator cannot preserve', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  @SyncCommand(
    targetField: 'deletedAt',
    value: SyncCommandValue.clockNow,
  )
  void removeLater();
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('must be a non-generic Future<void> method'),
    );
  });

  test('rejects named command values at generation time', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  @SyncCommand(targetField: 'deletedAt')
  Future<void> removeAt({required DateTime value});
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('must use one required positional parameter'),
    );
  });

  test('rejects mutable command targets as persisted state', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  abstract String status;

  @SyncCommand(targetField: 'status')
  Future<void> withdraw(String value);
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Persisted entity field `status` must be declared final'),
    );
  });

  test('rejects names reserved by generated collaboration APIs', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess(),
)
abstract class Note implements OwnedBy<Note, Account> {
  abstract final String collaborators;

}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('reserved for the generated collaboration API'),
    );
  });

  test(
    'identity ownership derives owner from id and omits unsupported APIs',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  ownership: Ownership.identity,
)
abstract class Profile implements OwnedBy<Profile, Profile> {
  abstract final String displayName;
}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/note.entity.g.dart': decodedMatches(
            allOf([
              contains('LocalId<Profile> get ownerId => id;'),
              isNot(contains("name: 'ownerId'")),
              isNot(contains('Profile create({')),
              isNot(contains('Future<void> remove()')),
            ]),
          ),
        },
      );
    },
  );

  test('identity ownership rejects a distinct owner type', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  ownership: Ownership.identity,
)
abstract class Profile implements OwnedBy<Profile, Account> {}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('must use the declaring entity as the exact OwnedBy Owner'),
    );
  });

  test('generates nominal conversions for an explicit co-identity', () async {
    const accountSource = r'''
import 'package:nodus/nodus.dart';

@Entity(ownership: Ownership.identity)
abstract class AccountProfile
    implements OwnedBy<AccountProfile, AccountProfile> {}
''';
    const publicProfileSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account_profile.dart';

@Entity(
  ownership: Ownership.identity,
  coIdentityWith: [AccountProfile],
)
abstract class PublicProfile
    implements OwnedBy<PublicProfile, PublicProfile> {}
''';
    const noteSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account_profile.dart';

@Entity()
abstract class Note implements OwnedBy<Note, AccountProfile> {}
''';
    final sources = _sources(noteSource)
      ..['nodus|lib/account_profile.dart'] = accountSource
      ..['nodus|lib/public_profile.dart'] = publicProfileSource;

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          contains('"coIdentityWith": [\n        "AccountProfile"'),
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains(
              'extension PublicProfileToAccountProfileCoIdentity '
              'on LocalId<PublicProfile>',
            ),
            contains('LocalId<AccountProfile> get asAccountProfileId =>'),
            contains('parseLocalId<AccountProfile>(value);'),
            contains('LocalId<PublicProfile> get asPublicProfileId =>'),
            contains('parseLocalId<PublicProfile>(value);'),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
      },
    );
  });

  test(
    'rejects co-identity without two identity-owned graph entities',
    () async {
      const accountSource = r'''
import 'package:nodus/nodus.dart';

@Entity(ownership: Ownership.identity)
abstract class AccountProfile
    implements OwnedBy<AccountProfile, AccountProfile> {}
''';
      const source = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account_profile.dart';

@Entity(coIdentityWith: [AccountProfile])
abstract class PublicProfile
    implements OwnedBy<PublicProfile, AccountProfile> {}
''';
      final sources = _sources(source)
        ..['nodus|lib/account_profile.dart'] = accountSource;

      final result = await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse);
      expect(result.errors.join('\n'), contains('Co-identity requires both'));
    },
  );

  test('non-deletable entities reject delete grants', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.delete, RlsPrincipal.owner),
  ],
)
abstract class Note implements OwnedBy<Note, Account> {}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Delete RLS grants require SoftDeletable'),
    );
  });

  test(
    'updatedAt is maintained locally but excluded from trusted sync',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  abstract final String body;
  abstract final DateTime updatedAt;

}

final class Account {}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/note.entity.g.dart': decodedMatches(
            allOf([
              contains(
                'syncPatch.merge(NoteFields.updatedAt.patch(mutationTime))',
              ),
              contains('syncPatch: syncPatch'),
              contains('_updatedAtStore.value = mutationTime'),
              contains('_updatedAtStore.value = oldUpdatedAt'),
              isNot(contains('set updatedAt(')),
              isNot(contains('required DateTime updatedAt,\n  }) {')),
            ]),
          ),
        },
      );
    },
  );
  test('rejects owner-scoped indexes for identity-owned entities', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  ownership: Ownership.identity,
)
abstract class Note implements OwnedBy<Note, Note> {
  @Indexed(unique: true, scope: IndexScope.owner)
  abstract final String key;
}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('cannot use an owner-scoped index'),
    );
  });

  test('generates compound indexes from persisted field symbols', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  indexes: [
    CompoundIndex.query([#createdAt]),
    CompoundIndex.query([#deletedAt, #createdAt]),
  ],
)
abstract class Note implements OwnedBy<Note, Account> {
  abstract final DateTime createdAt;
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains(
              'CREATE INDEX notes_created_at_id_idx '
              'ON notes (created_at, id)',
            ),
            contains(
              'CREATE INDEX notes_deleted_at_created_at_id_idx '
              'ON notes (deleted_at, created_at, id)',
            ),
          ]),
        ),
      },
    );
  });

  test('generates one unordered owner-pair uniqueness contract', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  indexes: [CompoundIndex.unorderedWithOwner(#friendId)],
)
abstract class Friendship
    implements OwnedBy<Friendship, Account>, SoftDeletable {
  abstract final LocalId<Account> friendId;
}

final class Account {}
''';
    final sources = _sources(source, fileName: 'friendship.dart');

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/friendship.entity.g.dart': decodedMatches(
          allOf([
            contains(
              'CREATE UNIQUE INDEX '
              'friendships_unordered_owner_id_friend_id_active_idx '
              'ON friendships (min(owner_id, friend_id), '
              'max(owner_id, friend_id)) WHERE deleted_at IS NULL',
            ),
            contains('unordered: true'),
            contains('liveOnly: true'),
            contains("'CHECK (owner_id <> friend_id)'"),
            contains("message: 'Must differ from the owner.'"),
            contains('if ((hasOwnerId ? remoteOwnerId : ownerId) =='),
            contains('(hasFriendId ? remoteFriendId : friendId))'),
          ]),
        ),
      },
    );
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains(
              'create unique index if not exists '
              'friendships_unordered_owner_id_friend_id_active_idx on '
              'public.friendships (least(owner_id, friend_id), '
              'greatest(owner_id, friend_id)) where deleted_at is null;',
            ),
            contains('check (owner_id <> friend_id)'),
          ]),
        ),
      },
    );
  });

  test('rejects unordered owner pairs with another nominal identity', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  indexes: [CompoundIndex.unorderedWithOwner(#targetId)],
)
abstract class Friendship implements OwnedBy<Friendship, Account> {
  abstract final LocalId<Target> targetId;
}

final class Account {}
final class Target {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'friendship.dart'),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains(
        'requires one immutable, non-null LocalId<Owner> field on a '
        'separately owned entity',
      ),
    );
  });

  test('generates typed conditional unique indexes', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  indexes: [
    CompoundIndex(
      [#taskKey],
      unique: true,
      condition: IndexCondition.oneOf(
        #status,
        [AssignmentStatus.pending, AssignmentStatus.accepted],
      ),
      exactLookup: true,
    ),
  ],
)
abstract class Assignment implements OwnedBy<Assignment, Account> {
  final String taskKey = '';
  final AssignmentStatus status = AssignmentStatus.pending;
}

enum AssignmentStatus { pending, accepted, declined, revoked }
final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains(
              'CREATE UNIQUE INDEX '
              'assignments_task_key_where_status_values_',
            ),
            contains(r"WHERE status IN (\'pending\', \'accepted\')"),
            contains('EntityUniqueConstraintCondition('),
            contains("fieldName: 'status'"),
            contains("values: const ['pending', 'accepted']"),
            contains('Assignment? byTaskKey('),
            contains('entity.status == AssignmentStatus.pending'),
            contains('entity.status == AssignmentStatus.accepted'),
          ]),
        ),
      },
    );
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains(
              'create unique index if not exists '
              'assignments_task_key_where_status_values_',
            ),
            contains("where status in ('pending', 'accepted')"),
          ]),
        ),
      },
    );
  });

  test(
    'a conditional unique index can require nullable fields to be absent',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  indexes: [
    CompoundIndex(
      [#taskKey],
      unique: true,
      condition: IndexCondition.oneOf(
        #status,
        [AssignmentStatus.pending],
        absent: [#occurrenceKey],
      ),
      exactLookup: true,
    ),
  ],
)
abstract class Assignment implements OwnedBy<Assignment, Account> {
  final String taskKey = '';
  final String? occurrenceKey = null;
  final AssignmentStatus status = AssignmentStatus.pending;
}

enum AssignmentStatus { pending, accepted }
final class Account {}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/note.entity.g.dart': decodedMatches(
            allOf([
              contains(
                r"WHERE status IN (\'pending\') AND occurrence_key IS NULL",
              ),
              contains("absentFieldNames: const ['occurrenceKey']"),
              contains('entity.occurrenceKey == null'),
            ]),
          ),
        },
      );
      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            contains("where status in ('pending') and occurrence_key is null"),
          ),
        },
      );
    },
  );

  test('a tombstone never holds an unconditional unique key', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(indexes: [CompoundIndex([#parentId, #kind], unique: true)])
abstract class Selection
    implements OwnedBy<Selection, Account>, SoftDeletable {
  abstract final String parentId;
  abstract final String kind;
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([contains('WHERE deleted_at IS NULL')]),
        ),
      },
    );
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('final class SelectionLookup'),
            contains('SelectionLookup.byParentAndKind('),
            contains('tombstones: TombstoneVisibility.exclude'),
            isNot(
              contains('String kind, {\n    TombstoneVisibility tombstones'),
            ),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          contains('(parent_id, kind) where deleted_at is null'),
        ),
      },
    );
  });

  test('rejects invalid conditional index declarations', () async {
    final cases = <(String, String)>[
      (
        'IndexCondition.oneOf(#missing, [AssignmentStatus.pending])',
        'field must be a persisted field symbol',
      ),
      ('IndexCondition.oneOf(#status, [])', 'values must be a non-empty set'),
      (
        'IndexCondition.oneOf(#status, [AssignmentStatus.pending, AssignmentStatus.pending])',
        'values must be a non-empty set',
      ),
      (
        'IndexCondition.oneOf(#status, [OtherStatus.pending])',
        'constants of its exact persisted type',
      ),
      (
        'IndexCondition.oneOf(#status, [AssignmentStatus.pending], '
            'absent: [#taskKey])',
        'absent fields must be nullable persisted field symbols',
      ),
    ];

    for (final (condition, expected) in cases) {
      final source =
          '''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  indexes: [
    CompoundIndex([#taskKey], unique: true, condition: $condition),
  ],
)
abstract class Assignment implements OwnedBy<Assignment, Account> {
  final String taskKey = '';
  final AssignmentStatus status = AssignmentStatus.pending;
}

enum AssignmentStatus { pending, accepted, declined, revoked }
enum OtherStatus { pending }
final class Account {}
''';
      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse, reason: condition);
      expect(result.errors.join('\n'), contains(expected), reason: condition);
    }
  });

  test(
    'a conditional unique index keeps exactly its declared predicate',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  indexes: [
    CompoundIndex(
      [#taskKey],
      unique: true,
      condition: IndexCondition.oneOf(#status, [AssignmentStatus.pending]),
    ),
  ],
)
abstract class Assignment
    implements OwnedBy<Assignment, Account>, SoftDeletable {
  final String taskKey = '';
  final AssignmentStatus status = AssignmentStatus.pending;
}

enum AssignmentStatus { pending, accepted }
final class Account {}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains("(task_key) where status in ('pending');"),
              isNot(contains('(task_key) where deleted_at is null')),
            ]),
          ),
        },
      );
    },
  );

  test('rejects invalid compound index declarations', () async {
    final cases = <(String, String)>[
      ('CompoundIndex([#createdAt])', 'requires at least two field symbols'),
      ('CompoundIndex.query([])', 'requires at least one field symbol'),
      (
        'CompoundIndex([#createdAt, #missing])',
        'field `missing` is not persisted',
      ),
      ('CompoundIndex([#createdAt, #createdAt])', 'cannot repeat a field'),
      (
        'CompoundIndex.query([#createdAt, #id])',
        'do not declare it explicitly',
      ),
    ];

    for (final (declaration, expected) in cases) {
      final source =
          '''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  indexes: [$declaration],
)
abstract class Note implements OwnedBy<Note, Account> {
  abstract final DateTime createdAt;
}

final class Account {}
''';
      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse, reason: declaration);
      expect(result.errors.join('\n'), contains(expected), reason: declaration);
    }
  });

  test('rejects owner-scoped compound indexes for identity entities', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  ownership: Ownership.identity,
  indexes: [
    CompoundIndex([#createdAt, #updatedAt], scope: IndexScope.owner),
  ],
)
abstract class Note implements OwnedBy<Note, Note> {
  abstract final DateTime createdAt;
  abstract final DateTime updatedAt;
}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains(
        'cannot use owner scope when entity ownership is identity-based',
      ),
    );
  });

  test(
    'rejects inferred entity-set accessors that collide with graph APIs',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class PersistenceFailure
    implements OwnedBy<PersistenceFailure, Account> {}

final class Account {}
''';

      final result = await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        _sources(source, fileName: 'persistence_failure.dart'),
        rootPackage: 'nodus',
      );

      expect(result.succeeded, isFalse);
      expect(
        result.errors.join('\n'),
        contains(
          'Entity-set accessor `persistenceFailures` conflicts with a '
          'generated entity-graph member',
        ),
      );
    },
  );

  test('rejects multiple authenticated owner types in one graph', () async {
    const first = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/accounts.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {}
''';
    const second = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/accounts.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Audit implements OwnedBy<Audit, Admin> {}
''';
    final sources = _sources(first, fileName: 'note.dart')
      ..['nodus|lib/audit.dart'] = second
      ..['nodus|lib/accounts.dart'] =
          'final class Account {}\nfinal class Admin {}';

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains(
        'Every separately owned entity in one graph must use the same '
        'OwnedBy Owner type',
      ),
    );
  });

  test(
    'accepts an explicit entity-set accessor for an inferred collision',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  setAccessor: 'domainFailures',
)
abstract class PersistenceFailure
    implements OwnedBy<PersistenceFailure, Account> {}

final class Account {}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        _sources(source, fileName: 'persistence_failure.dart'),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            contains('final PersistenceFailureSet domainFailures;'),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            isNot(contains("'commandName' = 'replaceRelationship'")),
          ),
        },
      );
    },
  );

  test('rejects entity names that collide with generated list types', () async {
    const taskSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Task implements OwnedBy<Task, Account> {}
''';
    const taskListSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class TaskList implements OwnedBy<TaskList, Account> {}
''';
    final sources = _sources(taskSource, fileName: 'task.dart')
      ..['nodus|lib/task_list.dart'] = taskListSource
      ..['nodus|lib/account.dart'] = 'final class Account {}';

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Generated collection type `TaskList` conflicts'),
    );
  });

  test(
    'derives an irregular entity-set accessor from table vocabulary',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  table: 'people',
)
abstract class Person implements OwnedBy<Person, Account> {}

final class Account {}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        _sources(source, fileName: 'person.dart'),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains('final PersonSet people;'),
              isNot(contains('final PersonSet persons;')),
            ]),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
        },
      );
    },
  );

  test('reuses table vocabulary for inferred inverse accessors', () async {
    const personSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/group.dart';

@Entity(
  cardinality: Cardinality.bounded,
  table: 'people',
)
abstract class Person implements OwnedBy<Person, Account> {
  @Reference(onDelete: ReferenceDeleteAction.restrict)
  abstract final LocalId<Group> groupId;
}
''';
    final sources = _sources(personSource, fileName: 'person.dart')
      ..['nodus|lib/account.dart'] = 'final class Account {}'
      ..['nodus|lib/group.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Group implements OwnedBy<Group, Account> {}
''';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('final class GroupPeople extends EntityList<Person>'),
            contains('GroupPeople people('),
            contains('return GroupPeople('),
            contains('Future<Person> create('),
            contains('groupId: _groupId'),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
      },
    );
  });

  test(
    'accepts a typed self-reference without treating it as a graph cycle',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Goal implements OwnedBy<Goal, Account> {
  @Reference(
    inverse: 'subgoals',
    onDelete: ReferenceDeleteAction.setNull,
  )
  abstract final LocalId<Goal>? parentGoalId;
}

final class Account {}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        _sources(source, fileName: 'goal.dart'),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains('extension GoalGoalParentGoalIdInverseRelationship'),
              contains('final class GoalSubgoals extends EntityList<Goal>'),
              contains('GoalSubgoals subgoals('),
              contains('return GoalSubgoals('),
              contains('parentGoalId: _parentGoalId'),
            ]),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            contains(
              'parent_goal_id uuid references public.goals (id) '
              'on delete set null deferrable initially deferred',
            ),
          ),
        },
      );
    },
  );

  test('binds inverse references in generated child creation APIs', () async {
    const parentSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Parent implements OwnedBy<Parent, Account> {}
''';
    const childSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/parent.dart';

@Entity(orderScope: [#parentId])
abstract class Child implements OwnedBy<Child, Account>, Ordered {
  @OwnerReference()
  @Reference(inverse: 'parentChildren', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Parent> parentId;

  abstract final String label;

  @Persisted(defaultValue: false)
  abstract final bool highlighted;
}
''';
    final sources = _sources(childSource, fileName: 'child.dart')
      ..['nodus|lib/account.dart'] = 'final class Account {}'
      ..['nodus|lib/parent.dart'] = parentSource;

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('final class ParentChildren extends EntityList<Child>'),
            isNot(contains('final class ParentParentChildren')),
            contains('Future<Child> create({'),
            contains('Future<Child> createFirst({'),
            contains('required String label'),
            contains('bool highlighted = false'),
            contains('parentId: _parentId'),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
      },
    );

    final collisionSources =
        _sources(
            childSource.replaceFirst(
              "inverse: 'parentChildren'",
              "inverse: 'list'",
            ),
            fileName: 'child.dart',
          )
          ..['nodus|lib/account.dart'] = 'final class Account {}'
          ..['nodus|lib/parent.dart'] = parentSource;
    final collision = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      collisionSources,
      rootPackage: 'nodus',
    );
    expect(collision.succeeded, isFalse);
    expect(
      collision.errors.join('\n'),
      contains('Generated inverse creation type `ParentList`'),
    );
  });

  test(
    'generates exact typed drafts for bounded aggregate-member inverses',
    () async {
      const parentSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Parent implements OwnedBy<Parent, Account> {}
''';
      const childSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/parent.dart';

@Entity(orderScope: [#parentId])
abstract class Child
    implements OwnedBy<Child, Account>, SoftDeletable, Ordered {
  @OwnerReference()
  @Reference(
    inverse: 'children',
    onDelete: ReferenceDeleteAction.cascade,
    inverseCardinality: Cardinality.bounded,
    aggregateMember: true,
  )
  abstract final LocalId<Parent> parentId;

  abstract final String label;
}
''';
      final sources = _sources(childSource, fileName: 'child.dart')
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/parent.dart'] = parentSource;

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains('extension ParentChildAggregateCollection on Parent'),
              contains('Future<ParentChildrenDraft> beginChildrenDraft('),
              contains(
                'final class ParentChildrenDraft implements '
                'AggregateCollectionDraft',
              ),
              contains('final lease = ParentChildren('),
              contains('final entities = await lease.loadAll();'),
              contains('factory ParentChildrenDraft.create('),
              contains('.beginCreate(id: id)'),
              contains('..parentId = _parentId'),
              contains('void replaceByPosition<V>('),
              contains('void replaceById<V>('),
              contains('void replaceByKey<V, K>('),
              contains('LocalId<Child> Function(V value)? idOf,'),
              contains(
                'final member = _revive(matched) ?? add(id: idOf?.call(value));',
              ),
              contains('List<ChildMutationDraft> get availableMembers'),
              contains('ChildMutationDraft activate('),
              contains('void order(Iterable<ChildMutationDraft> members)'),
              contains('tombstones: TombstoneVisibility.include'),
              contains('await member.entity!.restore()'),
              contains('await _entityGraph.transaction(() async {'),
              contains('await _entityGraph.childs.moveBefore(id, anchor)'),
              contains('final class ParentAggregateDraft implements'),
              contains('AggregateMutationDraft<Parent>'),
              contains('factory ParentAggregateDraft.create('),
              contains('Future<ParentAggregateDraft> beginAggregateEdit('),
              contains('result = await _saveRootTree()'),
              contains('await _children.save()'),
            ]),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
        },
      );
    },
  );

  test(
    'recursively composes nested aggregate members and lifecycle intent',
    () async {
      const parentSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Parent implements OwnedBy<Parent, Account> {}
''';
      const childSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/parent.dart';

@Entity()
abstract class Child
    implements OwnedBy<Child, Account>, SoftDeletable, Archivable {
  @OwnerReference()
  @Reference(
    inverse: 'children',
    onDelete: ReferenceDeleteAction.cascade,
    inverseCardinality: Cardinality.bounded,
    aggregateMember: true,
  )
  abstract final LocalId<Parent> parentId;

  abstract final String label;
}
''';
      const grandchildSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/child.dart';

@Entity()
abstract class Grandchild
    implements OwnedBy<Grandchild, Account>, SoftDeletable {
  @OwnerReference()
  @Reference(
    inverse: 'grandchildren',
    onDelete: ReferenceDeleteAction.cascade,
    inverseCardinality: Cardinality.bounded,
    aggregateMember: true,
  )
  abstract final LocalId<Child> childId;

  abstract final String value;
}
''';
      final sources = _sources(childSource, fileName: 'child.dart')
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/parent.dart'] = parentSource
        ..['nodus|lib/grandchild.dart'] = grandchildSource;

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains('final List<ChildAggregateDraft> _members;'),
              contains('ChildAggregateDraft.edit(entityGraph, entity),'),
              contains('ChildAggregateDraft.create(_entityGraph, id: id)'),
              contains('..root.parentId = _parentId;'),
              contains(
                'void setArchived('
                'ChildAggregateDraft member, bool archived)',
              ),
              contains(
                'archived ? await saved.archive() : await saved.unarchive();',
              ),
              contains('final class ChildAggregateDraft implements'),
              contains('required ChildGrandchildrenDraft grandchildren'),
              contains('await member._saveMemberTree();'),
            ]),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
        },
      );
    },
  );

  test('rejects an unbounded aggregate-member inverse', () async {
    const parentSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Parent implements OwnedBy<Parent, Account> {}
''';
    const childSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/parent.dart';

@Entity()
abstract class Child implements OwnedBy<Child, Account>, SoftDeletable {
  @OwnerReference()
  @Reference(
    inverse: 'children',
    onDelete: ReferenceDeleteAction.cascade,
    aggregateMember: true,
  )
  abstract final LocalId<Parent> parentId;

  abstract final String label;
}
''';
    final sources = _sources(childSource, fileName: 'child.dart')
      ..['nodus|lib/account.dart'] = 'final class Account {}'
      ..['nodus|lib/parent.dart'] = parentSource;

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains(
        'is an aggregate member but its `Parent.children` inverse is unbounded',
      ),
    );
  });

  test(
    'infers a bounded aggregate inverse from a unique bounded-target link',
    () async {
      const parentSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Parent implements OwnedBy<Parent, Account> {}
''';
      const optionSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Option implements OwnedBy<Option, Account> {}
''';
      const childSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/option.dart';
import 'package:nodus/parent.dart';

@Entity(
  indexes: [CompoundIndex([#parentId, #optionId], unique: true)],
)
abstract class Child implements OwnedBy<Child, Account>, SoftDeletable {
  @OwnerReference()
  @Reference(
    inverse: 'children',
    onDelete: ReferenceDeleteAction.cascade,
    aggregateMember: true,
  )
  abstract final LocalId<Parent> parentId;

  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Option> optionId;

  abstract final String value;
}
''';
      final sources = _sources(childSource, fileName: 'child.dart')
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/parent.dart'] = parentSource
        ..['nodus|lib/option.dart'] = optionSource;

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            contains('Future<ParentChildrenDraft> beginChildrenDraft('),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
        },
      );
    },
  );

  test(
    'generates one durable mutation handle for conventional active relationships',
    () async {
      const noteSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {}
''';
      final sources = _sources(noteSource, fileName: 'note.dart')
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/task_tag.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class TaskTag implements OwnedBy<TaskTag, Account> {}
'''
        ..['nodus|lib/note_tag_link.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/note.dart';
import 'package:nodus/task_tag.dart';

@Entity(
  cardinality: Cardinality.bounded,
  indexes: [CompoundIndex([#noteId, #taskTagId], unique: true)],
)
abstract class NoteTagLink
    implements OwnedBy<NoteTagLink, Account>, Activatable, Ordered {
  @OwnerReference()
  @Reference(
    inverse: 'tagLinks',
    onDelete: ReferenceDeleteAction.cascade,
  )
  abstract final LocalId<Note> noteId;

  @Reference(
    inverse: 'noteLinks',
    onDelete: ReferenceDeleteAction.cascade,
  )
  abstract final LocalId<TaskTag> taskTagId;

}
''';

      await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/note.entity.g.dart': decodedMatches(anything),
          'nodus|lib/task_tag.entity.g.dart': decodedMatches(anything),
          'nodus|lib/note_tag_link.entity.g.dart': decodedMatches(
            allOf([
              contains('_engine.createInGeneratedOrder('),
              contains('required LocalId<Note> noteId'),
              contains('noteId: noteId'),
              contains('Future<NoteTagLink> createFirst('),
              contains("final value = fields['noteId']"),
              contains(
                'field: NoteTagLinkFields._activePersistence,\n'
                '      value: true,',
              ),
              contains(
                'bool get generatedIsOrderMember =>\n'
                '      _deletedAtStore.value == null && _activeStore.value;',
              ),
              contains(
                'InactiveVisibility inactive = InactiveVisibility.exclude',
              ),
              contains('_inactivePredicate(inactive)'),
              contains(
                'InactiveVisibility.only => '
                'NoteTagLinkFields.active.equals(false)',
              ),
              contains(
                'String get generatedOrderScopeKey => '
                '_noteIdStore.value.value',
              ),
            ]),
          ),
        },
      );

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains(
                'final class NoteTagLinkRelationship '
                'extends EntityList<NoteTagLink>',
              ),
              contains(
                'static const noteTagLinkRelationship = '
                'RelationshipDefinition(',
              ),
              contains('RelationshipCardinalityResolution.boundedByLinkEntity'),
              contains('Future<void> link(LocalId<TaskTag> targetId)'),
              contains('Future<void> unlink(LocalId<TaskTag> targetId)'),
              contains(
                'Future<void> replace(Iterable<LocalId<TaskTag>> targetIds)',
              ),
              contains(
                'ReplaceActiveRelationshipCommand<NoteTagLink, Note, TaskTag>',
              ),
              contains('_coordinator.replaceActiveRelationship('),
              contains('.recordGeneratedExactOrder('),
              isNot(contains('await _entityGraph.noteTagLinks.reorder(')),
              contains('Future<void> moveBefore('),
              contains('Future<void> moveAfter('),
              contains('await _entityGraph.noteTagLinks.create('),
              contains('await existing.activate();'),
              contains('await existing.deactivate();'),
              contains('inactive: InactiveVisibility.include'),
              contains('noteId: _noteId'),
              contains('taskTagId: targetId'),
              contains('NoteTagLinkRelationship tagLinks('),
              contains('NoteTagLinkList noteLinks('),
              contains(
                'InactiveVisibility inactive = InactiveVisibility.exclude',
              ),
              contains('inactive: inactive'),
              contains('NoteTagLinkFields.active.equals(true)'),
              contains('NoteTagLinkFields.deletedAt.isNull'),
              contains('orderBy ?? entityGraph.noteTagLinks.canonicalOrder'),
              contains(
                'final class NoteTagLinkMembershipDraft implements '
                'AggregateCollectionDraft',
              ),
              contains(
                'Future<NoteTagLinkMembershipDraft> beginTagLinksDraft(',
              ),
              contains('final EntityList<NoteTagLink>? _lease;'),
              contains('final links = await lease.loadAll();'),
              contains('_lease?.dispose();'),
              contains('void replace(Iterable<LocalId<TaskTag>> targetIds)'),
              contains(
                'final class NoteAggregateDraft implements '
                'AggregateMutationDraft<Note>',
              ),
              contains('NoteTagLinkMembershipDraft get tagLinks'),
              contains('await _tagLinks.save()'),
            ]),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains('note_tag_links_note_id_task_tag_id_active_idx'),
              contains('(note_id, deleted_at, active, order_rank, id)'),
              contains('select note_id::text into order_scope_key'),
              contains('candidate.note_id::text = order_scope_key'),
              contains('member.deleted_at is null and member.active is true'),
              contains("array['deletedAt', 'active']"),
              contains("'commandName' = 'replaceRelationship'"),
              contains("hashtextextended('NoteTagLink:relationship:'"),
              contains('Exact relationship membership changed'),
              contains("'relatedChanges', related_changes"),
            ]),
          ),
        },
      );
    },
  );

  test('omits exact replacement for an unbounded active relationship', () async {
    const noteSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {}
''';
    final sources = _sources(noteSource, fileName: 'note.dart')
      ..['nodus|lib/account.dart'] = 'final class Account {}'
      ..['nodus|lib/task.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity()
abstract class Task implements OwnedBy<Task, Account> {}
'''
      ..['nodus|lib/note_task_link.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/note.dart';
import 'package:nodus/task.dart';

@Entity(
  indexes: [CompoundIndex([#noteId, #taskId], unique: true)],
)
abstract class NoteTaskLink
    implements OwnedBy<NoteTaskLink, Account>, Activatable, Ordered {
  @OwnerReference()
  @Reference(
    inverse: 'taskLinks',
    onDelete: ReferenceDeleteAction.cascade,
  )
  abstract final LocalId<Note> noteId;

  @Reference(
    inverse: 'noteLinks',
    onDelete: ReferenceDeleteAction.cascade,
  )
  abstract final LocalId<Task> taskId;
}
''';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('final class NoteTaskLinkRelationship'),
            contains('RelationshipCardinalityResolution.unboundedByDefault'),
            contains('Future<void> moveBefore('),
            contains('Future<void> moveAfter('),
            isNot(contains('Future<void> replace(')),
            isNot(contains('await _entityGraph.noteTaskLinks.reorder(')),
            isNot(contains('NoteTaskLinkMembershipDraft')),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
      },
    );

    final boundedInverseSources = Map<String, String>.of(sources);
    boundedInverseSources['nodus|lib/note_task_link.dart'] =
        boundedInverseSources['nodus|lib/note_task_link.dart']!.replaceFirst(
          "inverse: 'taskLinks',",
          "inverse: 'taskLinks',\n    inverseCardinality: Cardinality.bounded,",
        );
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      boundedInverseSources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('RelationshipCardinalityResolution.boundedByOwnerInverse'),
            contains('Future<void> replace('),
            contains('NoteTaskLinkMembershipDraft'),
            contains('NoteTaskLinkMembershipDraft get taskLinks'),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
      },
    );
  });

  test('generates the complete Archivable capability surface', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, Archivable {
  abstract final String title;
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('DateTime? get archivedAt {'),
            contains("assert(debugEntityFieldRead('Note', 'archivedAt'));"),
            contains('Future<void> archive()'),
            contains('Future<void> unarchive()'),
            contains('ArchiveVisibility archives = ArchiveVisibility.exclude'),
            contains('_archivePredicate(archives)'),
            contains(
              'ArchiveVisibility.only => NoteFields.archivedAt.isNotNull',
            ),
            contains('notes_owner_id_archived_at_idx'),
          ]),
        ),
      },
    );

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('NoteList.active('),
            contains('NoteList.archived('),
            contains('archives: ArchiveVisibility.only'),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(anything),
      },
    );
  });

  test('rejects members repeated by Archivable', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, Archivable {
  abstract final DateTime? archivedAt;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Archivable supplies `archivedAt`, `archive`, and `unarchive`'),
    );
  });

  test('generates ActivityTracked source and immutable ActivityOf entry', () async {
    const taskSource = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Task implements OwnedBy<Task, Account>, ActivityTracked {
  abstract final String title;

  @override
  String get activityLabel => title;

  @Persisted(defaultValue: false)
  abstract final bool status;

  @Action(values: [ActionValue(#status, true)])
  Future<void> complete();
}

final class Account {}
''';
    const activitySource = r'''
import 'package:nodus/nodus.dart';
import 'task.dart';

@Entity()
abstract class TaskActivity
    implements OwnedBy<TaskActivity, Account>, ActivityOf<Task, Account> {}
''';
    final sources = _sources(taskSource, fileName: 'task.dart')
      ..addAll(_sources(activitySource, fileName: 'task_activity.dart'));

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/task.entity.g.dart': decodedMatches(
          allOf([
            contains('ActivityTrackedEntityDescriptor'),
            contains("activityOperation: ActivityOperation.action('complete')"),
          ]),
        ),
        'nodus|lib/task_activity.entity.g.dart': decodedMatches(
          allOf([
            contains('ActivityEntryEntityDescriptor'),
            contains('LocalId<Task> get subjectId'),
            contains('ActivityOperation get operation'),
            contains('String get sourceOperationId'),
            isNot(contains('Future<TaskActivity> create(')),
          ]),
        ),
      },
    );

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('ActivityTrackingDefinition('),
            contains("sourceEntityType: 'Task'"),
            contains("activityEntityType: 'TaskActivity'"),
            contains('TaskActivityList.forTask('),
            contains('TaskActivityFields.subjectId.equals(taskId)'),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains('task_activities_select_source'),
            contains('task_activities_insert_source_operation'),
            contains("source_receipt.entity_type = 'Task'"),
            contains(
              "source_receipt.user_id = (current_operation -> 'patch' ->> 'actorId')::uuid",
            ),
            contains(
              "source_receipt.operation_id = (current_operation -> 'patch' ->> 'sourceOperationId')::uuid",
            ),
            predicate<String>(
              (sql) => changeRecipientsCase(sql, 'TaskActivity').contains(
                'where target_row.id = (select activity.subject_id from '
                'public.task_activities activity',
              ),
              'addresses activity to whoever may read its task',
            ),
          ]),
        ),
      },
    );
  });

  test('requires exactly one ActivityOf entry for a tracked source', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Task implements OwnedBy<Task, Account>, ActivityTracked {
  abstract final String title;

  @override
  String get activityLabel => title;
}

final class Account {}
''';

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'task.dart'),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('requires exactly one @Entity implementing ActivityOf'),
    );
  });

  test('infers direct collaboration from Collaborative', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note
    implements OwnedBy<Note, Account>, Collaborative<Account> {}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('Future<void> setCollaborator('),
            contains('SetCollaboratorCommand<Note, Account>'),
            isNot(contains('NoteCollaborators get collaborators')),
          ]),
        ),
      },
    );
  });

  test('requires Collaborative to use the owner principal type', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note
    implements OwnedBy<Note, Account>, Collaborative<OtherAccount> {}

final class Account {}
final class OtherAccount {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Collaborative<Principal> must use the entity owner type'),
    );
  });

  test('rejects members repeated by Activatable', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note
    implements OwnedBy<Note, Account>, Activatable {
  @Persisted(defaultValue: true)
  abstract final bool active;
}

final class Account {}
''';

    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('Activatable supplies `active`, `activate`, and `deactivate`'),
    );
  });

  test('generates internal ranked ordering from the Ordered capability', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

final class Account {}

@Entity(
  cardinality: Cardinality.bounded,
  indexes: [CompoundIndex.query([#deletedAt, #title])],
)
abstract class Note
    implements OwnedBy<Note, Account>, SoftDeletable, Ordered {
  abstract final String title;
}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('int get protocolVersion => 2'),
            contains(
              'static final _orderRank = '
              'PersistedComparableEntityField<Note, OrderRank>',
            ),
            contains("columnName: 'order_rank'"),
            contains(
              'OrderRank get generatedOrderRank => _orderRankStore.value',
            ),
            contains('EntityOrder<Note> get canonicalOrder =>'),
            contains('NoteFields._orderRank.ascending'),
            contains('tieBreakBy: (entity) => entity.id.value'),
            contains('_engine.createInGeneratedOrder('),
            contains('required bool first'),
            contains("'moveInOrder' => MoveOrderedCommand<Note>"),
            contains("'reorder' => ReorderOrderedCommand<Note>"),
            contains('OrderedDescriptor {'),
            contains("String orderScopeKey(JsonMap fields)"),
            contains("final value = fields['ownerId']"),
            contains('String get generatedOrderScopeKey =>'),
            contains('Future<void> moveBefore('),
            contains('Future<void> moveAfter('),
            contains('Future<void> prepend('),
            contains('Future<void> append('),
            contains('Future<void> reorder('),
            contains('prepareGeneratedOrderRank'),
            contains('recordGeneratedExactOrder'),
            contains('localPatch: change.patch'),
            contains('persistsEntityState: true'),
            contains('scopeBaseVersion: _engine.orderScopeVersionFor('),
            contains("'orderRank': NoteFields._orderRank.encode("),
            contains(
              'Future<Note> create({LocalId<Note>? id, required String title})',
            ),
            contains(
              'Future<Note> createFirst({LocalId<Note>? id, required String title})',
            ),
            contains('Future<Note> createAt({'),
            contains('OrderedPlacement placement = OrderedPlacement.last'),
            contains('NoteMutationDraft beginCreate({'),
            contains('placement: _createPlacement!'),
            contains(
              'placement: first ? OrderedPlacement.first : '
              'OrderedPlacement.last',
            ),
            isNot(contains('OrderRank get orderRank')),
            isNot(contains('static final orderRank')),
            contains('renamedFrom: null'),
            isNot(contains('int get sortOrder')),
            isNot(contains('moveTo')),
          ]),
        ),
      },
    );

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('orderBy ?? entityGraph.notes.canonicalOrder'),
            isNot(contains('NoteFields.orderRank')),
            isNot(contains('moveTo')),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains('order_rank text not null'),
            contains('(owner_id, deleted_at, order_rank, id)'),
            contains('(owner_id, deleted_at, title, id)'),
            contains("commandName' = 'moveInOrder'"),
            contains('pg_advisory_xact_lock'),
            contains(
              "order_scope_key := current_operation -> 'patch' ->> "
              "'ownerId';",
            ),
            contains('order_scope_membership_changed boolean;'),
            contains('if order_scope_membership_changed then'),
            contains('set version = version + 1'),
            matches(
              RegExp(
                r'select owner_id::text into order_scope_key.*'
                r'pg_advisory_xact_lock.*select candidate\.\* into canonical.*'
                r'for update;',
                dotAll: true,
              ),
            ),
            contains('candidate.owner_id::text = order_scope_key'),
            contains('local_entity_order_scopes'),
            contains('scopeBaseVersion'),
            contains("current_operation ? 'orderedCreate'"),
            contains(
              "not (current_operation ? 'orderedCreate') and not "
              "((current_operation -> 'patch') ? 'orderRank')",
            ),
            contains("array['placement', 'scopeBaseVersion']"),
            contains("current_operation -> 'orderedCreate' ->> 'placement'"),
            contains("'{patch,orderRank}'"),
            contains("array['placement', 'anchorId', 'scopeBaseVersion']"),
            contains("in ('before', 'after', 'first', 'last')"),
            contains("'commandName' = 'reorder'"),
            contains("array['orderedIds', 'scopeBaseVersion']"),
            contains('Exact ordered membership changed'),
            contains("'relatedChanges', related_changes"),
            contains('current_order_scope_version'),
            contains("lpad(next_order_rank::text, 78, '0')"),
            contains('with ordered_scope as ('),
            isNot(contains("array['afterId', 'beforeId'")),
          ]),
        ),
      },
    );
  });

  test('uses the complete bounded root for identity-owned ordering', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  ownership: Ownership.identity,
)
abstract class Account implements OwnedBy<Account, Account>, Ordered {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'account.dart'),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/account.entity.g.dart': decodedMatches(
          allOf([
            contains('.generatedIsOrderMember'),
            isNot(contains('entity.ownerId != _ownerId')),
            isNot(contains('entity.ownerId == target!.ownerId')),
          ]),
        ),
      },
    );
  });

  test('generates a null-safe composite sibling ordering scope', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  orderScope: [#parentNodeId],
)
abstract class Node implements OwnedBy<Node, Account>, Ordered {
  @Reference(
    inverse: 'children',
    onDelete: ReferenceDeleteAction.setNull,
  )
  abstract final LocalId<Node>? parentNodeId;

  abstract final String title;

  @Action()
  Future<void> reparent({required LocalId<Node>? parentNodeId});
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'node.dart'),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/node.entity.g.dart': decodedMatches(
          allOf([
            contains('nodes_parent_node_id_deleted_at_order_rank_id_idx'),
            contains("if (!fields.containsKey('ownerId'))"),
            contains("if (!fields.containsKey('parentNodeId'))"),
            contains(
              'List<EntityFieldDescriptor> get orderScopeFields => const [',
            ),
            contains('NodeFields._ownerIdPersistence'),
            contains('NodeFields._parentNodeIdPersistence'),
            contains('return encodeOrderScopeKey(['),
            contains("fields['ownerId']"),
            contains("fields['parentNodeId']"),
            contains(
              'String get generatedOrderScopeKey => encodeOrderScopeKey([',
            ),
            contains('required LocalId<Node>? parentNodeId'),
            contains('_engine.createInGeneratedOrder('),
            contains('NodeFields.ownerId.encode(_ownerId)'),
            contains('NodeFields.parentNodeId.encode(parentNodeId)'),
            contains('parentNodeId: parentNodeId'),
            contains(
              "'transferInOrder' => TransferOrderedCommand<Node>.fromWire(",
            ),
            contains(
              'Future<void> reparent({required LocalId<Node>? parentNodeId})',
            ),
            contains('prepareEntityOrderTransfer<Node>('),
            contains('recordEntityOrderTransfer<Node>('),
            contains(
              'targetScopeBaseVersion: transferPlan.targetScopeBaseVersion',
            ),
            contains('int get protocolVersion => 3'),
          ]),
        ),
      },
    );

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'node.dart'),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains('(owner_id, parent_node_id, deleted_at, order_rank, id)'),
            contains(
              "jsonb_build_array(current_operation -> 'patch' -> "
              "'ownerId', current_operation -> 'patch' -> "
              "'parentNodeId')::text",
            ),
            contains(
              'jsonb_build_array(candidate.owner_id, '
              'candidate.parent_node_id)::text = order_scope_key',
            ),
            contains(
              'member.owner_id is not distinct from canonical.owner_id and '
              'member.parent_node_id is not distinct from '
              'canonical.parent_node_id',
            ),
            contains('member.parent_node_id is not distinct from'),
            contains("'commandName' = 'transferInOrder'"),
            contains(
              "hashtextextended('Node:hierarchy:' || "
              'jsonb_build_array(canonical.owner_id)::text, 0)',
            ),
            contains('least(source_order_scope_key, target_order_scope_key)'),
            contains('with recursive ancestors(entity_id, parent_id) as ('),
            contains(
              "jsonb_build_object('scope', source_order_scope, 'version', "
              'source_order_scope_version)',
            ),
            contains(
              "jsonb_build_object('scope', target_order_scope, 'version', "
              'target_order_scope_version)',
            ),
            isNot(matches(RegExp(r'[ \t]+$', multiLine: true))),
          ]),
        ),
      },
    );
  });

  test('generates indexed transfer for an unbounded hierarchy', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(orderScope: [#parentNodeId])
abstract class Node implements OwnedBy<Node, Account>, Ordered {
  @Reference(
    inverse: 'children',
    onDelete: ReferenceDeleteAction.setNull,
  )
  abstract final LocalId<Node>? parentNodeId;

  @Action()
  Future<void> reparent({required LocalId<Node>? parentNodeId});
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'node.dart'),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/node.entity.g.dart': decodedMatches(
          allOf([
            contains('Future<Node> create('),
            contains('Future<void> reparent('),
            contains(') async {'),
            contains('await transferSink.prepareEntityOrderTransfer<Node>('),
            contains('_engine.moveInGeneratedOrder('),
            isNot(contains("'reorder' => ReorderOrderedCommand<Node>")),
          ]),
        ),
      },
    );
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'node.dart'),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains("'commandName' = 'transferInOrder'"),
            contains("hashtextextended('Node:hierarchy:'"),
            contains('rebalance_window_size := 8;'),
            contains('from unnest(rebalance_member_ids) with ordinality'),
            contains('as unnested(member_id, ordinality)'),
          ]),
        ),
      },
    );
  });

  test('an empty scope override selects the inferred owner lane', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded, orderScope: [])
abstract class Node implements OwnedBy<Node, Account>, Ordered {
  @Reference(
    inverse: 'children',
    onDelete: ReferenceDeleteAction.setNull,
  )
  abstract final LocalId<Node>? parentNodeId;
}

final class Account {}
''';

    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'node.dart'),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/node.entity.g.dart': decodedMatches(
          allOf([
            contains('NodeFields._ownerIdPersistence'),
            isNot(contains('NodeFields._parentNodeIdPersistence,')),
            contains('_engine.createInGeneratedOrder('),
            contains("'ownerId': NodeFields.ownerId.encode(_ownerId)"),
          ]),
        ),
      },
    );
  });

  test('rejects ambiguous or mutable explicit ordering scopes', () async {
    final cases = <(String, String, String)>[
      ('', '', 'Set the smallest explicit Entity.orderScope tuple'),
      ('orderScope: [#ownerId],', '', 'must omit inferred #ownerId'),
      (
        'orderScope: [#parentNodeId, #parentNodeId],',
        '',
        'cannot repeat a field',
      ),
      (
        'orderScope: [#missing],',
        '',
        'field `missing` must be a persisted scalar field',
      ),
      (
        'orderScope: [#parentNodeId],',
        '@Action()\n  Future<void> reparent({required '
            'LocalId<Node>? parentNodeId});\n  @Action()\n  '
            'Future<void> moveParent({required LocalId<Node>? parentNodeId});',
        'only one action that transfers its scope',
      ),
    ];
    for (final (scope, action, expected) in cases) {
      final source =
          '''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded, $scope)
abstract class Node implements OwnedBy<Node, Account>, Ordered {
  @Reference(
    inverse: 'children',
    onDelete: ReferenceDeleteAction.setNull,
  )
  abstract final LocalId<Node>? parentNodeId;
  $action
}

final class Account {}
''';
      final result = await testBuilder(
        localEntityBuilder(BuilderOptions.empty),
        _sources(source, fileName: 'node.dart'),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse);
      expect(result.errors.join('\n'), contains(expected));
    }

    const withoutCapability = r'''
import 'package:nodus/nodus.dart';

@Entity(orderScope: [])
abstract class Item implements OwnedBy<Item, Account> {}

final class Account {}
''';
    final result = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(withoutCapability, fileName: 'item.dart'),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('valid only when the entity implements Ordered'),
    );

    const multipleRecursiveScopes = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  orderScope: [#primaryParentId, #secondaryParentId],
)
abstract class Node implements OwnedBy<Node, Account>, Ordered {
  @Reference(
    inverse: 'primaryChildren',
    onDelete: ReferenceDeleteAction.setNull,
  )
  abstract final LocalId<Node>? primaryParentId;

  @Reference(
    inverse: 'secondaryChildren',
    onDelete: ReferenceDeleteAction.setNull,
  )
  abstract final LocalId<Node>? secondaryParentId;

  @Action()
  Future<void> reparent({
    required LocalId<Node>? primaryParentId,
    required LocalId<Node>? secondaryParentId,
  });
}

final class Account {}
''';
    final recursiveResult = await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(multipleRecursiveScopes, fileName: 'node.dart'),
      rootPackage: 'nodus',
    );
    expect(recursiveResult.succeeded, isFalse);
    expect(
      recursiveResult.errors.join('\n'),
      contains('multiple ancestry axes are ambiguous'),
    );
  });

  test(
    'rejects authored storage and movement APIs on Ordered entities',
    () async {
      final cases = <(String, String)>[
        (
          '@Persisted(defaultValue: 0)\n  abstract final int sortOrder;',
          'remove the public `sortOrder` field',
        ),
        (
          'abstract final String title;\n  @Action()\n  '
              'Future<void> moveTo({required String title});',
          'remove the entity-level `moveTo` method',
        ),
      ];

      for (final (declaration, expected) in cases) {
        final source =
            '''
import 'package:nodus/nodus.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account>, Ordered {
  $declaration
}

final class Account {}
''';
        final result = await testBuilder(
          localEntityBuilder(BuilderOptions.empty),
          _sources(source),
          rootPackage: 'nodus',
        );
        expect(result.succeeded, isFalse, reason: declaration);
        expect(
          result.errors.join('\n'),
          contains(expected),
          reason: declaration,
        );
      }
    },
  );

  test('generates indexed operations for an unbounded Ordered scope', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity()
abstract class Note implements OwnedBy<Note, Account>, Ordered {}

final class Account {}
''';
    await testBuilder(
      localEntityBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/note.entity.g.dart': decodedMatches(
          allOf([
            contains('Future<Note> create('),
            contains('Future<Note> createFirst('),
            contains('_engine.createInGeneratedOrder('),
            contains('_engine.moveInGeneratedOrder('),
            contains('placement: OrderedPlacement.before'),
            contains('placement: OrderedPlacement.after'),
            isNot(contains('Future<void> reorder(')),
            isNot(contains("'reorder' => ReorderOrderedCommand<Note>")),
            isNot(contains('_canonicalOrderedItems(')),
          ]),
        ),
      },
    );
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains('rebalance_window_size := 8;'),
            contains('limit rebalance_window_size + 1'),
            contains('from unnest(rebalance_member_ids) with ordinality'),
            contains('as unnested(member_id, ordinality)'),
            contains("'commandName' = 'moveInOrder'"),
            isNot(contains("'commandName' = 'reorder'")),
          ]),
        ),
      },
    );
  });

  test(
    'generates atomic collection operations for conventional ordering',
    () async {
      const source = r'''
import 'package:nodus/nodus.dart';

final class Account {}

@Entity(cardinality: Cardinality.bounded)
abstract class Note implements OwnedBy<Note, Account> {
  @Persisted(defaultValue: 0, minValue: 0)
  abstract final int sortOrder;

  @Action()
  Future<void> moveTo({required int sortOrder});
}

''';
      final sources = _sources(source)
        ..['nodus|lib/activity.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/note.dart';

@Entity(cardinality: Cardinality.unbounded)
abstract class Activity implements OwnedBy<Activity, Account> {
  @Persisted(defaultValue: 0, minValue: 0)
  abstract final int sortOrder;

  @Action()
  Future<void> moveTo({required int sortOrder});
}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains('final TestGraphEntityGraph _entityGraph;'),
              contains(
                'Future<void> reorder(Iterable<LocalId<Note>> entityIds)',
              ),
              contains('The ordered identities must exactly match'),
              contains('unawaited(byId[id]!.moveTo(sortOrder: index));'),
              contains('orderBy: orderBy ?? NoteFields.sortOrder.ascending()'),
              contains('Future<Note> prepend(Note Function() create)'),
              contains(
                'unawaited(entity.moveTo(sortOrder: entity.sortOrder + 1));',
              ),
              contains('if (!spec.where.test(created))'),
              contains('if (created.sortOrder != 0)'),
              contains(
                'orderBy: orderBy ?? ActivityFields.sortOrder.ascending()',
              ),
              isNot(contains('reorder(Iterable<LocalId<Activity>> entityIds)')),
              isNot(contains('prepend(Activity Function() create)')),
            ]),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            isNot(contains('local_entity_order_scopes')),
          ),
        },
      );
    },
  );

  test(
    'indexes every foreign key a partial or owner-led index leaves uncovered',
    () async {
      final sources =
          _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Board implements OwnedBy<Board, Account> {
  final String title = '';
}
''', fileName: 'board.dart')
            ..['nodus|lib/account.dart'] = 'final class Account {}'
            ..['nodus|lib/board_pin.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/board.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class BoardPin implements OwnedBy<BoardPin, Account>, SoftDeletable {
  @Indexed(unique: true, scope: IndexScope.owner)
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Board> boardId;
}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains(
                'create unique index if not exists '
                'board_pins_owner_id_board_id_active_idx on public.board_pins '
                '(owner_id, board_id) where deleted_at is null;',
              ),
              contains(
                'create index if not exists board_pins_board_id_idx '
                'on public.board_pins (board_id);',
              ),
              contains(
                'create index if not exists board_pins_owner_id_idx '
                'on public.board_pins (owner_id);',
              ),
              contains(
                'create index if not exists boards_owner_id_idx '
                'on public.boards (owner_id);',
              ),
            ]),
          ),
        },
      );
    },
  );

  test(
    'derives entity-backed collaboration from one workflow declaration',
    () async {
      const goalSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess.workflow(),
)
abstract class Goal implements OwnedBy<Goal, Account> {
  final String title = '';
}
''';
      final sources = _sources(goalSource, fileName: 'goal.dart')
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/goal_member.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.participant),
  ],
)
abstract class GoalMember
    implements
        OwnedBy<GoalMember, Account>,
        WorkflowMembership<Goal, Account, MembershipStatus> {
  @OwnerReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal> goalId;
}

enum MembershipStatus { pending, accepted, declined, revoked }
'''
        ..['nodus|lib/goal_requirement.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class GoalRequirement
    implements OwnedBy<GoalRequirement, Account>, SoftDeletable {
  @OwnerReference()
  @AccessReference()
  @Reference(
    inverse: 'requirements',
    onDelete: ReferenceDeleteAction.cascade,
  )
  abstract final LocalId<Goal> goalId;

  @AccessReference()
  @Reference(
    inverse: 'requiredBy',
    onDelete: ReferenceDeleteAction.cascade,
  )
  abstract final LocalId<Goal> requiredGoalId;
}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains('required LocalId<Account> memberId'),
              contains('GoalMemberFields.memberId.equals(accountId)'),
            ]),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains(
                'member_id uuid not null references auth.users (id) '
                'on delete cascade',
              ),
              contains(
                'create unique index if not exists '
                'goal_members_goal_id_member_id_active_idx '
                'on public.goal_members (goal_id, member_id) '
                'where deleted_at is null',
              ),
              contains(
                'member.goal_id = p_id\n'
                '      and member.member_id = auth.uid()\n'
                "      and member.status = 'accepted'",
              ),
              contains('create trigger goal_members_publish_access'),
              contains('after insert or update of status, deleted_at'),
              contains(
                "was_active := old.status = 'accepted'\n"
                '      and old.deleted_at is null;',
              ),
              contains("and audience_user_id = new.member_id"),
              contains('not is_active'),
              contains(
                "(current_operation -> 'patch' ->> 'ownerId')::uuid = "
                '(select target.owner_id from public.goals target where '
                "target.id = (current_operation -> 'patch' ->> 'goalId')::uuid)",
              ),
              isNot(contains('public.is_goal_members_reference')),
              contains(
                'create or replace function '
                'public.publish_goals_reference_access(',
              ),
              contains(
                'perform public.publish_goals_reference_access(\n'
                '    new.goal_id,\n'
                '    new.member_id,\n'
                '    exists (select 1 from public.goals shared_target where '
                'shared_target.id = new.goal_id and ',
              ),
              isNot(contains("commandName <> 'setCollaborator'")),
              contains(
                "(current_row.status = 'pending' and "
                "(p_patch -> 'status' #>> '{}') = 'accepted'",
              ),
              isNot(
                contains(
                  "current_row.status = 'declined' and "
                  "(p_patch -> 'status' #>> '{}') = 'accepted'",
                ),
              ),
              contains(
                "(current_row.status = 'declined' and "
                "(p_patch -> 'status' #>> '{}') = 'pending' and "
                '(public.is_goal_members_owner(p_id)))',
              ),
              contains(
                'create index if not exists goal_members_owner_id_idx '
                'on public.goal_members (owner_id);',
              ),
            ]),
          ),
        },
      );
    },
  );

  test(
    'separates workflow target preview from accepted collaborator access',
    () async {
      const taskSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/membership_status.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess.workflow(
    additionalReadableStates: [MembershipStatus.pending],
  ),
)
abstract class Task implements OwnedBy<Task, Account> {
  abstract final String title;

}
''';
      final sources = _sources(taskSource, fileName: 'task.dart')
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/membership_status.dart'] =
            'enum MembershipStatus { pending, accepted, revoked }'
        ..['nodus|lib/task_member.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/membership_status.dart';
import 'package:nodus/task.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.participant),
  ],
)
abstract class TaskMember implements OwnedBy<TaskMember, Account> {
  @OwnerReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;

  @AccessParticipant()
  abstract final LocalId<Account> memberId;

  @Persisted(defaultValue: MembershipStatus.pending, transitions: [
    AllowedTransition(
      MembershipStatus.pending,
      MembershipStatus.accepted,
      by: [RlsPrincipal.participant],
    ),
    AllowedTransition(
      MembershipStatus.accepted,
      MembershipStatus.revoked,
      by: [RlsPrincipal.owner],
    ),
  ])
  abstract final MembershipStatus status;

  @Action(values: [ActionValue(#status, MembershipStatus.accepted)])
  Future<void> accept();

  @Action(values: [ActionValue(#status, MembershipStatus.revoked)])
  Future<void> revoke();
}
'''
        ..['nodus|lib/task_attachment.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/task.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class TaskAttachment
    implements OwnedBy<TaskAttachment, Account> {
  @OwnerReference()
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;
}
''';

      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains(
                'create or replace function public.is_tasks_viewer(p_id uuid)',
              ),
              contains("and member.status in ('accepted', 'pending')"),
              contains('or (tasks.id in (select public.tasks_viewer_ids()))'),
              contains('or (public.is_tasks_collaborator(tasks.id))'),
              predicate<String>(
                (sql) =>
                    _sqlIdSetBody(sql, 'tasks_viewer_ids').contains(
                      "membership_member.status in ('accepted', 'pending')",
                    ) &&
                    _sqlIdSetBody(
                      sql,
                      'tasks_collaborator_ids',
                    ).contains("membership_member.status = 'accepted'"),
                'lists previewed tasks apart from collaborated ones',
              ),
              predicate<String>(
                (sql) => changeRecipientsCase(
                  sql,
                  'Task',
                ).contains("member.status in ('accepted', 'pending')"),
                'addresses task changes to pending invitees too',
              ),
              contains("was_visible := old.status in ('accepted', 'pending')"),
              contains(
                'after insert or update of status, deleted_at\n'
                'on public.task_members',
              ),
              contains('not is_visible'),
              contains(
                'if was_active = is_active and was_visible = is_visible then',
              ),
              contains(
                'if was_active is distinct from is_active then\n'
                '    perform public.publish_tasks_reference_access(',
              ),
              contains(
                "member.status = 'accepted' and member.deleted_at is null",
              ),
            ]),
          ),
        },
      );
    },
  );

  test('read-only workflow members read the target graph while only editors '
      'write it', () async {
    final sources = _editPermissionSources(
      canEdit: '@Persisted(defaultValue: true, updateBy: [RlsPrincipal.owner])',
    );

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            predicate<String>(
              (sql) => _sqlFunctionBody(
                sql,
                'public.is_tasks_editor(p_id uuid)',
              ).contains('and member.can_edit'),
              'grants edits only to members allowed to edit',
            ),
            predicate<String>(
              (sql) => !_sqlFunctionBody(
                sql,
                'public.is_tasks_collaborator(p_id uuid)',
              ).contains('can_edit'),
              'keeps every accepted member a reader',
            ),
            contains('or (tasks.id in (select public.tasks_viewer_ids()))'),
            contains('or (public.is_tasks_editor(tasks.id))'),
            predicate<String>(
              (sql) =>
                  _sqlPolicy(sql, 'task_attachments_select').contains(
                    'task_attachments.task_id in (select '
                    'public.tasks_collaborator_ids())',
                  ) &&
                  !_sqlPolicy(
                    sql,
                    'task_attachments_select',
                  ).contains('is_tasks_editor'),
              'lets read-only members read attachments',
            ),
            predicate<String>(
              (sql) =>
                  _sqlPolicy(
                    sql,
                    'task_attachments_insert',
                  ).contains('public.is_tasks_editor(') &&
                  !_sqlPolicy(
                    sql,
                    'task_attachments_insert',
                  ).contains('is_tasks_collaborator'),
              'lets only editors attach to the task',
            ),
            predicate<String>(
              (sql) => _sqlFunctionBody(
                sql,
                'public.is_task_attachments_reference_write(p_id uuid)',
              ).contains('public.is_tasks_editor('),
              'authorizes pushed attachment writes for editors only',
            ),
          ]),
        ),
      },
    );
  });

  test(
    'rejects an edit permission its member could grant themselves',
    () async {
      final result = await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        _editPermissionSources(canEdit: '@Persisted(defaultValue: true)'),
        rootPackage: 'nodus',
      );
      expect(result.succeeded, isFalse);
      expect(
        result.errors.join('\n'),
        contains(
          'requires a non-null bool `can_edit` with a default that its '
          'participant cannot update',
        ),
      );
    },
  );

  test('composed components follow workflow preview access and precede their '
      'aggregate in pulls', () async {
    final sources =
        _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/document.dart';
import 'package:nodus/membership_status.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess.workflow(
    additionalReadableStates: [MembershipStatus.pending],
  ),
)
abstract class Task implements OwnedBy<Task, Account> {
  @Composition()
  abstract final LocalId<Document> documentId;
}
''', fileName: 'task.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}'
          ..['nodus|lib/membership_status.dart'] =
              'enum MembershipStatus { pending, accepted, revoked }'
          ..['nodus|lib/document.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity()
abstract class Document implements OwnedBy<Document, Account>, Component {}
'''
          ..['nodus|lib/task_member.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/membership_status.dart';
import 'package:nodus/task.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.participant),
  ],
)
abstract class TaskMember implements OwnedBy<TaskMember, Account> {
  @OwnerReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;

  @AccessParticipant()
  abstract final LocalId<Account> memberId;

  @Persisted(defaultValue: MembershipStatus.pending, transitions: [
    AllowedTransition(
      MembershipStatus.pending,
      MembershipStatus.accepted,
      by: [RlsPrincipal.participant],
    ),
    AllowedTransition(
      MembershipStatus.accepted,
      MembershipStatus.revoked,
      by: [RlsPrincipal.owner],
    ),
  ])
  abstract final MembershipStatus status;

  @Action(values: [ActionValue(#status, MembershipStatus.accepted)])
  Future<void> accept();

  @Action(values: [ActionValue(#status, MembershipStatus.revoked)])
  Future<void> revoke();
}
''';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            predicate<String>((sql) {
              final start = sql.lastIndexOf(
                'function public.is_documents_relationship_select(p_id uuid)',
              );
              final body = sql.substring(start, sql.indexOf(r'$$;', start));
              return body.contains("member.status in ('accepted', 'pending')");
            }, 'derives component select from task preview access'),
            contains(
              "    perform public.publish_documents_relationship_access(\n"
              "      target_row.document_id,\n"
              "      new.member_id\n"
              "    );\n"
              "    delete from public.local_entity_changes\n"
              "    where entity_type = 'Task'",
            ),
          ]),
        ),
      },
    );
  });

  test('a component readable through its aggregate is written only by its '
      'owner', () async {
    final sources =
        _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/document.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess.direct(),
)
abstract class Task implements OwnedBy<Task, Account> {
  @Composition()
  abstract final LocalId<Document> documentId;
}
''', fileName: 'task.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}'
          ..['nodus|lib/document.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity()
abstract class Document implements OwnedBy<Document, Account>, Component {}
'''
          ..['nodus|lib/paragraph.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/document.dart';

@Entity(
  grants: [
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.reference),
    RlsGrant(RlsOperation.update, RlsPrincipal.reference),
    RlsGrant(RlsOperation.delete, RlsPrincipal.reference),
  ],
)
abstract class Paragraph implements OwnedBy<Paragraph, Account>, SoftDeletable {
  @OwnerReference()
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Document> documentId;

  abstract final String text;
}
''';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            predicate<String>(
              (sql) => _sqlFunctionBody(
                sql,
                'public.is_paragraphs_reference(p_id uuid)',
              ).contains('public.is_documents_relationship_select('),
              'lets everyone who sees the aggregate read the paragraphs',
            ),
            predicate<String>((sql) {
              final body = _sqlFunctionBody(
                sql,
                'public.is_paragraphs_reference_write(p_id uuid)',
              );
              return body.contains('public.is_documents_owner(') &&
                  !body.contains('relationship_select');
            }, 'lets only the document owner change or delete them'),
          ]),
        ),
      },
    );
  });

  test('a participant is fixed once shared, and a value only they may change '
      'starts at its default', () async {
    final sources = _sources(
      r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.participant),
  ],
)
abstract class Pairing implements OwnedBy<Pairing, Account> {
  @AccessParticipant()
  abstract final LocalId<Account> partnerId;

  @Persisted(defaultValue: false, updateBy: [RlsPrincipal.owner])
  abstract final bool ownerShares;

  @Persisted(defaultValue: false, updateBy: [RlsPrincipal.participant])
  abstract final bool partnerShares;
}
''',
      fileName: 'pairing.dart',
    )..['nodus|lib/account.dart'] = 'final class Account {}';

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            // A patch may change the sharing choices, never the participant.
            contains(
              "jsonb_object_keys(p_patch) key where not (key = any("
              "array['ownerShares', 'partnerShares']::text[]))",
            ),
            contains(
              "raise exception 'Invalid initial value for partnerShares'",
            ),
            isNot(contains("'Invalid initial value for ownerShares'")),
          ]),
        ),
      },
    );
  });

  test('rejects non-enum workflow readable states', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess.workflow(
    additionalReadableStates: [1],
  ),
)
abstract class Goal implements OwnedBy<Goal, Account> {}

final class Account {}
''';

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'goal.dart'),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('additionalReadableStates must contain enum constants'),
    );
  });

  test('rejects a workflow target without its membership entity', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess.workflow(),
)
abstract class Goal implements OwnedBy<Goal, Account> {}

final class Account {}
''';

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source, fileName: 'goal.dart'),
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('workflow collaboration requires one synchronized'),
    );
  });

  test('rejects a workflow accepted state from another enum', () async {
    const goalSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/access_status.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess.workflow(
    acceptedState: AccessStatus.approved,
  ),
)
abstract class Goal implements OwnedBy<Goal, Account> {}
''';
    final sources = _sources(goalSource, fileName: 'goal.dart')
      ..['nodus|lib/account.dart'] = 'final class Account {}'
      ..['nodus|lib/access_status.dart'] = 'enum AccessStatus { approved }'
      ..['nodus|lib/goal_member.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.participant),
  ],
)
abstract class GoalMember implements OwnedBy<GoalMember, Account> {
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal> goalId;

  @AccessParticipant()
  abstract final LocalId<Account> memberId;

  @Persisted(defaultValue: MembershipStatus.pending, transitions: [
    AllowedTransition(
      MembershipStatus.pending,
      MembershipStatus.approved,
      by: [RlsPrincipal.participant],
    ),
    AllowedTransition(
      MembershipStatus.approved,
      MembershipStatus.revoked,
      by: [RlsPrincipal.owner],
    ),
  ])
  abstract final MembershipStatus status;

  @Action(values: [ActionValue(#status, MembershipStatus.approved)])
  Future<void> approve();

  @Action(values: [ActionValue(#status, MembershipStatus.revoked)])
  Future<void> revoke();
}

enum MembershipStatus { pending, approved, revoked }
''';

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
    );
    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains('requires an immutable enum `status`'),
    );
  });

  test('agent reads name each list of rows that point to an entity through '
      'several fields after the field', () async {
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources('''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@AgentAccess()
@Entity(cardinality: Cardinality.unbounded)
abstract class Task implements OwnedBy<Task, Account>, SoftDeletable {
  abstract final String title;
}
''', fileName: 'task.dart')
        ..['nodus|lib/task_dependency.dart'] = '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/task.dart';

@AgentAccess()
@Entity(cardinality: Cardinality.unbounded)
abstract class TaskDependency
    implements OwnedBy<TaskDependency, Account>, Activatable {
  @OwnerReference()
  @AccessReference()
  @Reference(inverse: 'blockerLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;

  @Reference(inverse: 'blockedLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> blockerTaskId;
}
'''
        ..['nodus|lib/account.dart'] = 'final class Account {}',
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          predicate<String>((sql) {
            final start = sql.indexOf(
              'create or replace function public.agent_tool_get_task(',
            );
            final getTask = sql.substring(start, sql.indexOf(r'$$;', start));
            return getTask.contains("'taskDependenciesByTaskId', coalesce((") &&
                getTask.contains(
                  "'taskDependenciesByBlockerTaskId', coalesce((",
                ) &&
                !getTask.contains("'taskDependencies', coalesce((");
          }, 'names both lists of task dependencies after their field'),
        ),
      },
    );
  });

  test('agent tools offer allowed text values and take a variant that '
      'references the item it is for', () async {
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources('''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/habit.dart';
import 'package:nodus/task.dart';

sealed class Source {
  const Source();
}

final class TaskSource extends Source {
  const TaskSource(this.taskId);

  @Reference(onDelete: ReferenceDeleteAction.cascade)
  final LocalId<Task> taskId;
}

final class HabitSource extends Source {
  const HabitSource(this.habitId);

  @Reference(onDelete: ReferenceDeleteAction.cascade)
  final LocalId<Habit> habitId;
}

/// A plan to start one task or habit.
@AgentAccess(create: true, edit: true)
@Entity(cardinality: Cardinality.bounded)
abstract class Plan implements OwnedBy<Plan, Account>, SoftDeletable {
  @PersistedVariant()
  abstract final Source source;

  @Persisted(allowedValues: ['barbell', 'book'])
  abstract final String? icon;
}
''', fileName: 'plan.dart')
        ..['nodus|lib/task.dart'] = '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.unbounded)
abstract class Task implements OwnedBy<Task, Account>, SoftDeletable {
  abstract final String title;
}
'''
        ..['nodus|lib/habit.dart'] = '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.unbounded)
abstract class Habit implements OwnedBy<Habit, Account>, SoftDeletable {
  abstract final String name;
}
'''
        ..['nodus|lib/account.dart'] = 'final class Account {}',
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            matches(
              RegExp(
                r'"icon": \{\s*"type": \[\s*"string",\s*"null"\s*\],\s*'
                r'"enum": \[\s*"barbell",\s*"book",\s*null\s*\]',
              ),
            ),
            matches(
              RegExp(
                r'"taskId": \{\s*"type": \[\s*"string",\s*"null"\s*\],\s*'
                r'"format": "uuid",\s*"description": "Part of `source`',
              ),
            ),
            contains(
              "'taskId', coalesce(p_arguments -> 'taskId', 'null'::jsonb)",
            ),
            contains(
              "'habitId', coalesce(p_arguments -> 'habitId', 'null'::jsonb)",
            ),
          ]),
        ),
      },
    );
  });

  group('a reference matching its target', () {
    Map<String, String> sources({String matching = '#habitId'}) =>
        _sources('''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/habit.dart';
import 'package:nodus/question.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Choice implements OwnedBy<Choice, Account> {
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Habit> habitId;

  @Reference(
    onDelete: ReferenceDeleteAction.cascade,
    matching: [$matching],
  )
  abstract final LocalId<Question> questionId;

  abstract final String label;
}
''', fileName: 'choice.dart')
          ..['nodus|lib/question.dart'] = '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/habit.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Question implements OwnedBy<Question, Account> {
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Habit> habitId;
}
'''
          ..['nodus|lib/habit.dart'] = '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Habit implements OwnedBy<Habit, Account> {
  abstract final String name;
}
'''
          ..['nodus|lib/account.dart'] = 'final class Account {}';

    test('names it in one foreign key with the reference', () async {
      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources(),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            anything,
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains(
                'create unique index if not exists questions_id_habit_id_idx '
                'on public.questions (id, habit_id);',
              ),
              contains(
                '  foreign key (question_id, habit_id) references '
                'public.questions (id, habit_id) on delete cascade '
                'deferrable initially deferred',
              ),
            ]),
          ),
        },
      );
    });

    test('refuses a field the target does not hold', () async {
      final result = await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources(matching: '#label'),
        rootPackage: 'nodus',
      );

      expect(result.succeeded, isFalse);
      expect(
        result.errors.join('\n'),
        contains(
          '@Reference.matching names `label`, which is not a persisted '
          'field of `Question`.',
        ),
      );
    });
  });

  test('agent tools derive action values, lock provided rows, move rows, '
      'and keep links free of cycles', () async {
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources('''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

enum Level { low, high }

@AgentAccess(edit: true, reorder: true, list: false, locked: [#provided])
@Entity(cardinality: Cardinality.unbounded)
abstract class Task implements OwnedBy<Task, Account>, SoftDeletable, Ordered {
  abstract final String title;

  @Persisted(defaultValue: false, editable: false)
  abstract final bool provided;

  @Persisted(defaultValue: 0, minValue: 0, maxValue: 100)
  abstract final int score;

  @Persisted(defaultValue: Level.low)
  abstract final Level level;

  abstract final DateTime? ratedAt;

  /// Rates the task.
  @AgentTool(name: 'rate_task')
  @Action(
    derive: {
      #level: Banded(#score, bounds: [50], values: [Level.low, Level.high]),
      #ratedAt: ClockNow(),
    },
  )
  Future<void> rate({required int score});
}
''', fileName: 'task.dart')
        ..['nodus|lib/task_dependency.dart'] = '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/task.dart';

@AgentAccess(
  link: true,
  linkTool: 'add_task_blocker',
  unlinkTool: 'remove_task_blocker',
)
@Acyclic(
  from: #taskId,
  to: #blockerTaskId,
  cycle: 'That task already waits on this one.',
)
@Entity(
  cardinality: Cardinality.unbounded,
  indexes: [CompoundIndex([#taskId, #blockerTaskId], unique: true)],
)
abstract class TaskDependency
    implements OwnedBy<TaskDependency, Account>, Activatable {
  @OwnerReference()
  @AccessReference()
  @Reference(inverse: 'blockerLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;

  @Reference(inverse: 'blockedLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> blockerTaskId;
}
'''
        ..['nodus|lib/account.dart'] = 'final class Account {}',
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('Future<void> requireTaskDependency('),
            contains("message: 'That task already waits on this one.'"),
            contains('TaskDependencyFields.active.equals(true)'),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains('create or replace function public.agent_tool_rate_task('),
            contains(
              "'level', to_jsonb(case when (public.agent_required(p_arguments, "
              "'score') #>> '{}')::numeric < 50 then 'low' else 'high' end)",
            ),
            contains("'ratedAt', public.agent_now()"),
            contains(
              'This task is provided by the app and cannot be changed by an '
              'agent',
            ),
            contains('create or replace function public.agent_tool_move_task('),
            isNot(contains('public.agent_tool_list_tasks(')),
            contains('create or replace function public.agent_tool_get_task('),
            contains("'commandName', 'moveInOrder'"),
            contains(
              'create or replace function public.agent_tool_add_task_blocker(',
            ),
            contains('create trigger task_dependencies_acyclic'),
            contains("raise exception 'That task already waits on this one.'"),
          ]),
        ),
      },
    );
  });

  test('a no-cycle link over a bounded hierarchy reads ancestors from the '
      'loaded set', () async {
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources('''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Goal implements OwnedBy<Goal, Account>, SoftDeletable {
  @Reference(
    inverse: 'subgoals',
    onDelete: ReferenceDeleteAction.cascade,
    hierarchy: true,
  )
  abstract final LocalId<Goal>? parentGoalId;
}
''', fileName: 'goal.dart')
        ..['nodus|lib/goal_step.dart'] = '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';

@Acyclic(
  from: #goalId,
  to: #stepId,
  cycle: 'That goal already leads to this one.',
  hierarchy: 'Those goals are already joined.',
  throughHierarchy: true,
)
@Entity(
  cardinality: Cardinality.bounded,
  indexes: [CompoundIndex([#goalId, #stepId], unique: true)],
)
abstract class GoalStep implements OwnedBy<GoalStep, Account>, Activatable {
  @OwnerReference()
  @AccessReference()
  @Reference(inverse: 'stepLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal> goalId;

  @Reference(inverse: 'goalLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal> stepId;
}
'''
        ..['nodus|lib/account.dart'] = 'final class Account {}',
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('Future<void> requireGoalStep('),
            contains('next = goals.byPresentId(next!)?.parentGoalId;'),
            isNot(contains('goals.loadPresentById(next!)')),
            contains("message: 'Those goals are already joined.'"),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains('create trigger goal_steps_acyclic'),
            contains("raise exception 'Those goals are already joined.'"),
            contains('where row.parent_goal_id = reach.id'),
            contains(
              'create trigger goal_steps_acyclic_move before update of '
              'parent_goal_id on public.goals',
            ),
          ]),
        ),
      },
    );
  });

  group('a no-cycle link through the tops of a hierarchy', () {
    Map<String, String> sources({required bool hierarchy}) =>
        _sources('''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.unbounded)
abstract class Task implements OwnedBy<Task, Account>, SoftDeletable {
  @Reference(
    inverse: 'steps',
    onDelete: ReferenceDeleteAction.cascade,
    hierarchy: true,
  )
  abstract final LocalId<Task>? parentTaskId;
}
''', fileName: 'task.dart')
          ..['nodus|lib/task_dependency.dart'] =
              '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/task.dart';

@Acyclic(
  from: #taskId,
  to: #blockerTaskId,
  cycle: 'That task already waits on this one.',
  ${hierarchy ? "hierarchy: 'A step already belongs to its task.'," : ''}
  topCycle: 'Those tasks would wait on each other through their steps.',
)
@Entity(
  cardinality: Cardinality.unbounded,
  indexes: [CompoundIndex([#taskId, #blockerTaskId], unique: true)],
)
abstract class TaskDependency
    implements OwnedBy<TaskDependency, Account>, Activatable {
  @OwnerReference()
  @AccessReference()
  @Reference(inverse: 'blockerLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;

  @Reference(inverse: 'blockedLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> blockerTaskId;
}
'''
          ..['nodus|lib/account.dart'] = 'final class Account {}';

    test('climbs to the top of each linked row and follows only the links '
        'of rows at the top, in the app and the schema, on links and '
        'moves', () async {
      await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources(hierarchy: true),
        rootPackage: 'nodus',
        outputs: {
          'nodus|lib/nodus.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
            anything,
          ),
          'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
          'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
            allOf([
              contains(
                'Future<({LocalId<Task>? parent})?> rowOf(LocalId<Task> id) =>',
              ),
              contains('(row) => (parent: row.parentTaskId),'),
              contains('if (tops.contains(taskId)) {'),
              contains(
                "message: 'Those tasks would wait on each other through "
                "their steps.'",
              ),
            ]),
          ),
          'nodus|supabase/nodus/schema.sql': decodedMatches(
            allOf([
              contains(
                'where row.id = reach.parent and row.deleted_at is null',
              ),
              contains(
                'where reach.parent is null and link.task_id = reach.id',
              ),
              contains(
                'select 1 from reach where reach.id = new.task_id and '
                'reach.parent is null',
              ),
              contains(
                "raise exception 'Those tasks would wait on each other "
                "through their steps.'",
              ),
              contains(
                'create trigger task_dependencies_acyclic_top_move after '
                'update of parent_task_id on public.tasks',
              ),
              contains(
                'where link.task_id = (select top.id from top) and '
                'link.active and row.deleted_at is null',
              ),
            ]),
          ),
        },
      );
    });

    test('needs the hierarchy rule', () async {
      final result = await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources(hierarchy: false),
        rootPackage: 'nodus',
      );

      expect(result.succeeded, isFalse);
      expect(
        result.errors.join('\n'),
        contains('Acyclic.topCycle needs Acyclic.hierarchy: TaskDependency.'),
      );
    });
  });

  test('actions require finished linked work and answers match their '
      'questions', () async {
    final sources =
        _sources('''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/job.dart';
import 'package:nodus/project_job.dart';

@Entity(cardinality: Cardinality.unbounded)
abstract class Project implements OwnedBy<Project, Account>, SoftDeletable {
  @Persisted(defaultValue: false)
  abstract final bool finished;

  @Action(
    values: [ActionValue(#finished, true)],
    requires: [
      RequireLinked(ProjectJob, label: 'jobs', done: {#state: [JobState.done]}),
    ],
  )
  Future<void> finish();
}
''', fileName: 'project.dart')
          ..['nodus|lib/account.dart'] = 'final class Account {}'
          ..['nodus|lib/job.dart'] = '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

enum JobState { open, done }

@Entity(cardinality: Cardinality.unbounded)
abstract class Job implements OwnedBy<Job, Account>, SoftDeletable {
  @Persisted(defaultValue: JobState.open)
  abstract final JobState state;

  @Persisted(
    reserved: ['Inbox'],
    reservedUnless: #origin,
    reservedMessage: 'Inbox is taken.',
  )
  abstract final String title;

  abstract final String? origin;
}
'''
          ..['nodus|lib/project_job.dart'] = '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/job.dart';
import 'package:nodus/project.dart';

@Entity(
  cardinality: Cardinality.unbounded,
  indexes: [CompoundIndex([#projectId, #jobId], unique: true)],
)
abstract class ProjectJob implements OwnedBy<ProjectJob, Account>, Activatable {
  @OwnerReference()
  @AccessReference()
  @Reference(inverse: 'jobLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Project> projectId;

  @Reference(inverse: 'projectLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Job> jobId;
}
'''
          ..['nodus|lib/question.dart'] = '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

enum QuestionKind { number, choice }

@Entity(cardinality: Cardinality.unbounded)
abstract class Question implements OwnedBy<Question, Account>, SoftDeletable {
  abstract final QuestionKind kind;
  abstract final String label;
  abstract final double? minValue;
  abstract final double? maxValue;
}
'''
          ..['nodus|lib/choice.dart'] = '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/question.dart';

@Entity(cardinality: Cardinality.unbounded)
abstract class Choice implements OwnedBy<Choice, Account>, SoftDeletable {
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Question> questionId;
}
'''
          ..['nodus|lib/reply.dart'] = '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/choice.dart';
import 'package:nodus/question.dart';

sealed class ReplyValue {
  const ReplyValue();
}

final class NumberReply extends ReplyValue {
  const NumberReply(this.numberValue);
  final double numberValue;
}

final class ChoiceReply extends ReplyValue {
  const ChoiceReply(this.choiceId);
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  final LocalId<Choice> choiceId;
}

@Answers(
  question: #questionId,
  kind: #kind,
  cases: {QuestionKind.number: #numberValue, QuestionKind.choice: #choiceId},
  label: #label,
  number: #numberValue,
  min: #minValue,
  max: #maxValue,
  option: #choiceId,
  optionQuestion: #questionId,
)
@Entity(cardinality: Cardinality.unbounded)
abstract class Reply implements OwnedBy<Reply, Account>, SoftDeletable {
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Question> questionId;

  @PersistedVariant()
  abstract final ReplyValue value;
}
''';
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([
            contains('Future<void> requireFinish('),
            contains('const {JobState.done}.contains(row.state)'),
            contains(
              r"'Cannot finish project with incomplete $kind. "
              r"Finish all linked $kind first.'",
            ),
            contains('void requireReply({'),
            contains('QuestionKind.number => value is NumberReply,'),
            contains('is outside its valid range.'),
            contains('option.questionId != question.id'),
          ]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            contains(
              'create or replace function public.projects_finish_unfinished(',
            ),
            contains("target.state in ('done')"),
            contains(
              "check (origin is not null or lower(btrim(title)) not in ('inbox'))",
            ),
            contains('create trigger replies_answers'),
            contains("raise exception '% has an answer of the wrong kind.'"),
            contains("raise exception '% has an invalid option.'"),
          ]),
        ),
      },
    );
  });

  test('rejects reserved Dart words as entity-set accessors', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  setAccessor: 'switch',
)
abstract class Note implements OwnedBy<Note, Account> {}

final class Account {}
''';

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains(
        'Invalid entity-set accessor `switch`. Use a lowerCamelCase Dart identifier.',
      ),
    );
  });

  test('rejects table vocabulary that resolves to a Dart keyword', () async {
    const source = r'''
import 'package:nodus/nodus.dart';

@Entity(
  cardinality: Cardinality.bounded,
  table: 'switch',
)
abstract class Note implements OwnedBy<Note, Account> {}

final class Account {}
''';

    final result = await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _sources(source),
      rootPackage: 'nodus',
    );

    expect(result.succeeded, isFalse);
    expect(
      result.errors.join('\n'),
      contains(
        'Invalid entity-set accessor `switch`. Use a lowerCamelCase Dart identifier.',
      ),
    );
  });
  test('personal references keep each account\'s links to a shared row '
      'its own', () async {
    final ownLinks = contains(
      'TaskTagLinkFields.ownerId.equals(_entityGraph.accountId)',
    );
    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      _personalTagSources(),
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          allOf([ownLinks, contains('ownerId: _entityGraph.accountId.value')]),
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            predicate<String>(
              (sql) => _sqlPolicy(sql, 'task_tag_links_select').contains(
                '((select auth.uid()) = owner_id) and '
                '((public.is_tasks_owner(task_tag_links.task_id) or '
                'task_tag_links.task_id in (select '
                'public.tasks_collaborator_ids())))',
              ),
              'lets only the link owner read it while they read the task',
            ),
            predicate<String>(
              (sql) => _sqlPolicy(sql, 'task_tag_links_update').contains(
                'public.is_tasks_collaborator(task_tag_links.task_id)',
              ),
              'stops changes once the owner no longer reads the task',
            ),
            contains(
              'if not (public.is_tasks_owner(('
              "current_operation -> 'patch' ->> 'sourceId')::uuid) or "
              'public.is_tasks_collaborator(('
              "current_operation -> 'patch' ->> 'sourceId')::uuid)) or exists (",
            ),
            contains(
              '         select 1 from public.task_tag_links other\n'
              "         where other.task_id = (current_operation -> 'patch' "
              "->> 'sourceId')::uuid\n"
              '           and other.tag_id = requested.target_id\n'
              '           and other.owner_id <> auth.uid()',
            ),
            contains(
              '    and member.active\n'
              '    and member.deleted_at is null\n'
              '    and member.owner_id = auth.uid()\n',
            ),
            contains(
              "  select requested.link_id, auth.uid(), (current_operation -> "
              "'patch' ->> 'sourceId')::uuid, requested.target_id, true, 1",
            ),
            predicate<String>((sql) {
              final recipients = changeRecipientsCase(sql, 'TaskTagLink');
              return recipients.contains('select p_owner_id') &&
                  !recipients.contains('union');
            }, 'addresses each link to its owner alone'),
          ]),
        ),
      },
    );
  });

  test('personal references refuse every other way to own or share the '
      'row', () async {
    for (final (sources, message) in [
      (
        _personalTagSources(
          reference: '@PersonalReference()\n  @OwnerReference()',
        ),
        '@PersonalReference makes the row belong to the account that links it',
      ),
      (
        _personalTagSources(
          grants:
              'grants: [RlsGrant(RlsOperation.select, RlsPrincipal.owner), '
              'RlsGrant(RlsOperation.select, RlsPrincipal.reference)],',
        ),
        '@PersonalReference requires one non-null reference',
      ),
    ]) {
      final result = await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
      );

      expect(result.succeeded, isFalse);
      expect(result.errors.join('\n'), contains(message));
    }
  });

  test('editor grants let a target\'s editors manage its memberships while '
      'the rows stay the owner\'s', () async {
    final sources = _editPermissionSources(
      canEdit:
          '@Persisted(defaultValue: false, '
          'updateBy: [RlsPrincipal.owner, RlsPrincipal.editor])',
      memberGrants:
          'RlsGrant(RlsOperation.select, RlsPrincipal.editor), '
          'RlsGrant(RlsOperation.insert, RlsPrincipal.editor), '
          'RlsGrant(RlsOperation.update, RlsPrincipal.editor),',
    );

    await testBuilder(
      inferredEntityGraphBuilder(BuilderOptions.empty),
      sources,
      rootPackage: 'nodus',
      outputs: {
        'nodus|lib/nodus.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.explain.g.json': decodedMatches(
          anything,
        ),
        'nodus|test/nodus_test_harness.g.dart': decodedMatches(anything),
        'nodus|lib/src/generated/nodus.runtime.g.dart': decodedMatches(
          anything,
        ),
        'nodus|supabase/nodus/schema.sql': decodedMatches(
          allOf([
            predicate<String>(
              (sql) => _sqlFunctionBody(
                sql,
                'public.is_task_members_target_editor(p_id uuid)',
              ).contains('public.is_tasks_editor('),
              'derives membership editors from the task\'s editors',
            ),
            for (final policy in [
              'task_members_select',
              'task_members_insert',
              'task_members_update',
            ])
              predicate<String>(
                (sql) => _sqlPolicy(sql, policy).contains(
                  '(public.is_tasks_editor(task_members.task_id)) and '
                  '((task_members.owner_id = (select target.owner_id from '
                  'public.tasks target where target.id = '
                  'task_members.task_id)))',
                ),
                'opens $policy to editors on rows the task owner owns',
              ),
            contains(
              "(current_row.status = 'accepted' and (p_patch -> 'status' "
              "#>> '{}') = 'revoked' and (public.is_task_members_owner(p_id) "
              'or public.is_task_members_target_editor(p_id)))',
            ),
            contains(
              "public.is_tasks_owner((current_operation -> 'patch' ->> "
              "'taskId')::uuid) or public.is_tasks_editor(("
              "current_operation -> 'patch' ->> 'taskId')::uuid)",
            ),
            contains(
              "if (current_operation -> 'patch' ->> 'memberId')::uuid = "
              "(current_operation -> 'patch' ->> 'ownerId')::uuid then",
            ),
            predicate<String>(
              (sql) => !_sqlPolicy(
                sql,
                'task_members_delete',
              ).contains('is_tasks_editor'),
              'keeps deletion with the owner',
            ),
          ]),
        ),
      },
    );
  });

  test('editor grants need a workflow membership whose target has '
      'editors', () async {
    final withoutEditors =
        _editPermissionSources(
          canEdit: '@Persisted(defaultValue: false)',
          memberGrants: 'RlsGrant(RlsOperation.insert, RlsPrincipal.editor),',
        )..update(
          'nodus|lib/task.dart',
          (source) =>
              source.replaceFirst("editPermissionField: 'can_edit',", ''),
        );
    for (final (sources, message) in [
      (
        _editPermissionSources(
          canEdit: '@Persisted(defaultValue: false)',
          memberGrants: 'RlsGrant(RlsOperation.delete, RlsPrincipal.editor),',
        ),
        'Target editors invite, withdraw, and renew memberships; they cannot '
            'delete them.',
      ),
      (
        _editPermissionSources(canEdit: '@Persisted(defaultValue: false)')
          ..update(
            'nodus|lib/task_attachment.dart',
            (source) => source.replaceFirst(
              '@Entity(cardinality: Cardinality.bounded)',
              '@Entity(cardinality: Cardinality.bounded, grants: ['
                  'RlsGrant(RlsOperation.select, RlsPrincipal.owner), '
                  'RlsGrant(RlsOperation.insert, RlsPrincipal.editor)])',
            ),
          ),
        'is not a workflow membership.',
      ),
      (withoutEditors, 'has no editors besides its owner'),
    ]) {
      final result = await testBuilder(
        inferredEntityGraphBuilder(BuilderOptions.empty),
        sources,
        rootPackage: 'nodus',
      );

      expect(result.succeeded, isFalse);
      expect(result.errors.join('\n'), contains(message));
    }
  });
}

Map<String, String> _editPermissionSources({
  required String canEdit,
  String memberGrants = '',
}) =>
    _sources(r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/membership_status.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess.workflow(
    additionalReadableStates: [MembershipStatus.pending],
    editPermissionField: 'can_edit',
  ),
)
abstract class Task implements OwnedBy<Task, Account> {
  abstract final String title;
}
''', fileName: 'task.dart')
      ..['nodus|lib/account.dart'] = 'final class Account {}'
      ..['nodus|lib/membership_status.dart'] =
          'enum MembershipStatus { pending, accepted, revoked }'
      ..['nodus|lib/task_member.dart'] =
          '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/membership_status.dart';
import 'package:nodus/task.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.participant),
    $memberGrants
  ],
)
abstract class TaskMember implements OwnedBy<TaskMember, Account> {
  @OwnerReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;

  @AccessParticipant()
  abstract final LocalId<Account> memberId;

  @Persisted(defaultValue: MembershipStatus.pending, transitions: [
    AllowedTransition(
      MembershipStatus.pending,
      MembershipStatus.accepted,
      by: [RlsPrincipal.participant],
    ),
    AllowedTransition(
      MembershipStatus.accepted,
      MembershipStatus.revoked,
      by: [RlsPrincipal.owner],
    ),
  ])
  abstract final MembershipStatus status;

  $canEdit
  abstract final bool canEdit;

  @Action(values: [ActionValue(#status, MembershipStatus.accepted)])
  Future<void> accept();

  @Action(values: [ActionValue(#status, MembershipStatus.revoked)])
  Future<void> revoke();
}
'''
      ..['nodus|lib/task_attachment.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/task.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class TaskAttachment
    implements OwnedBy<TaskAttachment, Account> {
  @OwnerReference()
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;
}
''';

/// A task shared with editors, and each account's own tags on it.
Map<String, String> _personalTagSources({
  String reference = '@PersonalReference()',
  String grants = '',
}) =>
    _editPermissionSources(
        canEdit:
            '@Persisted(defaultValue: true, updateBy: [RlsPrincipal.owner])',
      )
      ..['nodus|lib/tag.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Tag implements OwnedBy<Tag, Account> {
  abstract final String name;
}
'''
      ..['nodus|lib/task_tag_link.dart'] =
          '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/tag.dart';
import 'package:nodus/task.dart';

@Entity(
  cardinality: Cardinality.bounded,
  indexes: [CompoundIndex([#taskId, #tagId], unique: true)],
  $grants
)
abstract class TaskTagLink
    implements OwnedBy<TaskTagLink, Account>, Activatable {
  $reference
  @Reference(inverse: 'tagLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;

  @Reference(inverse: 'taskLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Tag> tagId;
}
''';

/// The last definition of [signature], which wins over earlier placeholders.
String _sqlFunctionBody(String sql, String signature) {
  final start = sql.lastIndexOf('function $signature');
  if (start < 0) return '';
  return sql.substring(start, sql.indexOf(r'$$;', start));
}

/// The definition of the generated set-returning function [name], past the
/// empty placeholder declared before the graph defines it.
String _sqlIdSetBody(String sql, String name) => _sqlFunctionBody(
  sql,
  'public.$name()\nreturns setof uuid language sql stable',
);

String _sqlPolicy(String sql, String name) {
  final start = sql.indexOf('create policy $name ');
  if (start < 0) return '';
  return sql.substring(start, sql.indexOf('\n', start));
}

/// A task whose steps share whatever relationships grant on it.
String _steppedTaskSource({bool hierarchy = true}) =>
    '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

enum TaskStatus { todo, done }

@Entity(cardinality: Cardinality.unbounded)
abstract class Task implements OwnedBy<Task, Account>, SoftDeletable {
  @Reference(
    inverse: 'steps',
    onDelete: ReferenceDeleteAction.cascade,
    ${hierarchy ? 'hierarchy: true,' : ''}
    inheritsAccess: true,
  )
  abstract final LocalId<Task>? parentTaskId;

  abstract final String title;

  @Persisted(
    defaultValue: TaskStatus.todo,
    transitions: [AllowedTransition(TaskStatus.todo, TaskStatus.done)],
  )
  abstract final TaskStatus status;

  @Action(values: [ActionValue(#status, TaskStatus.done)])
  Future<void> complete();
}
''';

/// A goal whose subgoals count its collaborators as their own.
String _nestedGoalSource({
  bool hierarchy = true,
  bool collaboration = true,
  bool ordered = false,
  bool reparent = false,
}) =>
    '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/membership_status.dart';

@Entity(
  cardinality: Cardinality.bounded,
  ${collaboration ? "collaboration: CollaborationAccess.workflow(additionalReadableStates: [MembershipStatus.pending], editPermissionField: 'can_edit')," : ''}
  ${ordered ? 'orderScope: [#parentGoalId],' : ''}
)
abstract class Goal implements OwnedBy<Goal, Account>, SoftDeletable${ordered ? ', Ordered' : ''} {
  @Reference(
    inverse: 'subgoals',
    onDelete: ReferenceDeleteAction.cascade,
    ${hierarchy ? 'hierarchy: true,' : ''}
    inheritsCollaboration: true,
  )
  abstract final LocalId<Goal>? parentGoalId;

  abstract final String title;

  ${reparent ? '@Action() Future<void> reparent({required LocalId<Goal>? parentGoalId});' : ''}
}
''';

/// A goal whose invited members read it before they accept.
const _invitingGoalSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/membership_status.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess.workflow(
    additionalReadableStates: [MembershipStatus.pending],
    editPermissionField: 'can_edit',
  ),
)
abstract class Goal implements OwnedBy<Goal, Account> {
  abstract final String title;
}
''';

/// A project whose owner names its collaborators directly.
const _sharedProjectSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class Project
    implements OwnedBy<Project, Account>, Collaborative<Account> {}
''';

/// A project that is also a step of another project.
const _projectStepSource = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/project.dart';

@Acyclic(from: #projectId, to: #stepId, cycle: 'Those projects already join.')
@Entity(
  cardinality: Cardinality.bounded,
  indexes: [CompoundIndex([#projectId, #stepId], unique: true)],
)
abstract class ProjectStep
    implements OwnedBy<ProjectStep, Account>, Activatable {
  @OwnerReference()
  @AccessReference()
  @Reference(inverse: 'stepLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Project> projectId;

  @AccessTarget(operations: [RlsOperation.select])
  @Reference(inverse: 'projectLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Project> stepId;
}
''';

/// A goal that is also a step of another goal, read by that goal's readers.
String _goalStepSource({
  bool acyclic = true,
  bool activatable = true,
  String accessTarget = '@AccessTarget(operations: [RlsOperation.select])',
}) =>
    '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';

${acyclic ? "@Acyclic(from: #goalId, to: #stepId, cycle: 'That goal already leads to this one.')" : ''}
@Entity(
  cardinality: Cardinality.bounded,
  indexes: [CompoundIndex([#goalId, #stepId], unique: true)],
)
abstract class GoalStep
    implements OwnedBy<GoalStep, Account>${activatable ? ', Activatable' : ''} {
  @OwnerReference()
  @AccessReference()
  @Reference(inverse: 'stepLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal> goalId;

  $accessTarget
  @Reference(inverse: 'goalLinks', onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal> stepId;
}
''';

/// A goal shared with editors, a task linked into it, the task's review by a
/// chosen reviewer, and the review's check requests.
Map<String, String> _reviewedTaskSources({
  bool withGoalLink = true,
  bool editorAccess = true,
  bool referenceInsert = false,
  bool ownerWritesThrough = true,
  String? blockedTransition =
      'AllowedTransition(TaskStatus.todo, TaskStatus.done, '
      'relationshipBlockedBy: [_checked])',
}) {
  final sources =
      _sources(
          '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/review.dart';

enum TaskStatus { todo, done }

const _checked = ActiveReferrer(
  Review,
  #taskId,
  activeStates: [ReviewStatus.accepted],
);

@Entity(cardinality: Cardinality.unbounded)
abstract class Task implements OwnedBy<Task, Account> {
  abstract final String title;

  @Persisted(
    defaultValue: TaskStatus.todo,
    transitions: [
      ${blockedTransition ?? 'AllowedTransition(TaskStatus.todo, TaskStatus.done)'},
      AllowedTransition(TaskStatus.done, TaskStatus.todo),
    ],
  )
  abstract final TaskStatus status;

  @Action(values: [ActionValue(#status, TaskStatus.done)])
  Future<void> complete();

  @Action(values: [ActionValue(#status, TaskStatus.todo)])
  Future<void> reopen();
}
''',
          fileName: 'task.dart',
        )
        ..['nodus|lib/account.dart'] = 'final class Account {}'
        ..['nodus|lib/review.dart'] =
            '''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/task.dart';

enum ReviewStatus { pending, accepted }

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    ${referenceInsert ? 'RlsGrant(RlsOperation.insert, RlsPrincipal.reference),' : ''}
    RlsGrant(RlsOperation.update, RlsPrincipal.participant),
  ],
)
abstract class Review implements OwnedBy<Review, Account> {
  @OwnerReference(${ownerWritesThrough ? '' : 'writeThrough: false'})
  @AccessTarget(operations: [RlsOperation.select])
  ${editorAccess ? '@RelationshipEditorAccess()' : ''}
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;

  @AccessParticipant()
  abstract final LocalId<Account> reviewerId;

  @Persisted(
    defaultValue: ReviewStatus.pending,
    transitions: [
      AllowedTransition(
        ReviewStatus.pending,
        ReviewStatus.accepted,
        by: [RlsPrincipal.participant],
      ),
    ],
  )
  abstract final ReviewStatus status;

  @Action(values: [ActionValue(#status, ReviewStatus.accepted)])
  Future<void> accept();
}
'''
        ..['nodus|lib/review_request.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/review.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.reference),
    RlsGrant(RlsOperation.insert, RlsPrincipal.reference),
  ],
)
abstract class ReviewRequest implements OwnedBy<ReviewRequest, Account> {
  @OwnerReference(targetField: #reviewerId)
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Review> reviewId;
}
''';
  if (withGoalLink) {
    sources
      ..['nodus|lib/membership_status.dart'] =
          'enum MembershipStatus { pending, accepted, revoked }'
      ..['nodus|lib/goal.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';

@Entity(
  cardinality: Cardinality.bounded,
  collaboration: CollaborationAccess.workflow(editPermissionField: 'can_edit'),
)
abstract class Goal implements OwnedBy<Goal, Account> {
  abstract final String title;
}
'''
      ..['nodus|lib/goal_member.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';
import 'package:nodus/membership_status.dart';

@Entity(
  cardinality: Cardinality.bounded,
  grants: [
    RlsGrant(RlsOperation.select, RlsPrincipal.owner),
    RlsGrant(RlsOperation.select, RlsPrincipal.participant),
    RlsGrant(RlsOperation.insert, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.owner),
    RlsGrant(RlsOperation.update, RlsPrincipal.participant),
  ],
)
abstract class GoalMember implements OwnedBy<GoalMember, Account> {
  @OwnerReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal> goalId;

  @AccessParticipant()
  abstract final LocalId<Account> memberId;

  @Persisted(defaultValue: MembershipStatus.pending, transitions: [
    AllowedTransition(
      MembershipStatus.pending,
      MembershipStatus.accepted,
      by: [RlsPrincipal.participant],
    ),
    AllowedTransition(
      MembershipStatus.accepted,
      MembershipStatus.revoked,
      by: [RlsPrincipal.owner],
    ),
  ])
  abstract final MembershipStatus status;

  @Persisted(defaultValue: false, updateBy: [RlsPrincipal.owner])
  abstract final bool canEdit;

  @Action(values: [ActionValue(#status, MembershipStatus.accepted)])
  Future<void> accept();

  @Action(values: [ActionValue(#status, MembershipStatus.revoked)])
  Future<void> revoke();

  @Action()
  Future<void> setCanEdit({required bool canEdit});
}
'''
      ..['nodus|lib/goal_task_link.dart'] = r'''
import 'package:nodus/nodus.dart';
import 'package:nodus/account.dart';
import 'package:nodus/goal.dart';
import 'package:nodus/task.dart';

@Entity(cardinality: Cardinality.bounded)
abstract class GoalTaskLink implements OwnedBy<GoalTaskLink, Account> {
  @OwnerReference()
  @AccessReference()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Goal> goalId;

  @AccessTarget()
  @Reference(onDelete: ReferenceDeleteAction.cascade)
  abstract final LocalId<Task> taskId;
}
''';
  }
  return sources;
}

Map<String, String> _sources(
  String source, {
  bool includeGraph = true,
  String fileName = 'note.dart',
}) => {
  'nodus|lib/$fileName': source,
  if (includeGraph) r'nodus|$package$': '',
  if (includeGraph)
    'nodus|nodus.lock': '''
{
  "formatVersion": 1,
  "packageName": "nodus",
  "graphName": "TestGraph",
  "schemaVersion": 1,
  "schemaFingerprint": null,
  "targets": ["supabase"],
  "defaultTarget": "supabase"
}
''',
  'nodus|lib/nodus.dart': '''
export 'src/annotations.dart';

typedef JsonMap = Map<String, Object?>;

abstract interface class PersistedScalarValue<Wire extends Object> {
  Wire toScalar();
}

abstract interface class GeneratedEntityAccess<E> {}

abstract interface class OwnedBy<Self, Owner> {
  LocalId<Self> get id;
  LocalId<Owner> get ownerId;
  DateTime? get deletedAt;
  ServerVersion get serverVersion;
  GeneratedEntityAccess<Self> get generatedAccess;
}

abstract interface class SoftDeletable {
  DateTime? get deletedAt;
  Future<void> remove();
  Future<void> restore();
}

abstract interface class Archivable {
  DateTime? get archivedAt;
  Future<void> archive();
  Future<void> unarchive();
}

abstract interface class Ordered {}

abstract interface class Component {}

abstract interface class Activatable {
  bool get active;
  Future<void> activate();
  Future<void> deactivate();
}

abstract interface class Collaborative<Principal> {
  Future<void> setCollaborator(
    LocalId<Principal> collaboratorId, {
    required bool active,
  });
}

abstract interface class WorkflowMembership<Target, Principal, Status> {
  LocalId<Principal> get memberId;
  Status get status;
  Future<void> accept();
  Future<void> decline();
  Future<void> revoke();
  Future<void> reinvite();
}

abstract interface class ActivityTracked {
  String get activityLabel;
}

abstract interface class ActivityOf<Subject, Actor> {
  LocalId<Subject> get subjectId;
  LocalId<Actor> get actorId;
  ActivityOperation get operation;
  String get label;
  String get sourceOperationId;
  DateTime get occurredAt;
}

final class ActivityOperation implements PersistedScalarValue<String> {
  const ActivityOperation.fromScalar(this.value);

  final String value;

  @override
  String toScalar() => value;
}
''',
  'nodus|lib/src/annotations.dart': File(
    'lib/src/annotations.dart',
  ).readAsStringSync(),
};
