import { useState } from 'react';
import type { FeedCard, FeedEvent } from '@/features/feed';
import {
  formatGoalDay,
  formatGoalPeriod,
  goalTitle,
  goalTodayKey,
  useGoalMetrics,
} from '@/features/goals';
import { useMemberLookup } from '@/features/groups';
import {
  canEditMySeasonGoals,
  stageRecapFigures,
  stageRecapHabitsText,
  stageRecapState,
  stageRecapTitle,
  useSeasons,
  useSeasonStageRecap,
  type Season,
} from '@/features/seasons';
import { cn } from '@/shared/lib';
import { Button, CheckIcon } from '@/shared/ui';

function field(data: unknown, key: string): unknown {
  return typeof data === 'object' && data !== null && !Array.isArray(data)
    ? (data as Record<string, unknown>)[key]
    : undefined;
}

const SEASON_EVENTS = [
  'season_announced',
  'season_started',
  'season_goal_corrected',
  'season_habit_changed',
  'season_goal_adjusted',
  'season_stage_recap',
];
/** Events about one person (shown also when the season was cancelled later). */
const PERSON_EVENTS = [
  'season_goal_corrected',
  'season_habit_changed',
  'season_goal_adjusted',
  'season_stage_recap',
];
/** Goal lines a stage recap shows before "und 2 weitere". */
const RECAP_GOALS = 4;

/**
 * A season card's lines: a new season (with "Einrichten" for participants whose setup is
 * open), the start, an admin's correction of someone's goal (never its values), a season
 * habit's rule changed (after an admin opened it, or in the window at a stage's start), a
 * season goal adjusted in that window, and a participant's stage recap. A cancelled season
 * says so on all of them.
 */
export function CardSeason({
  card,
  onOpenSetup,
}: {
  card: FeedCard;
  onOpenSetup: (seasonId: string) => void;
}) {
  const seasons = useSeasons().data ?? [];
  const seasonOf = (e: FeedEvent) => seasons.find((s) => s.id === field(e.data, 'seasonId'));
  const said = new Set<string>();
  const events = card.events.filter((e) => {
    if (!SEASON_EVENTS.includes(e.type)) return false;
    // A cancelled season says "abgesagt" once, not on its announcement and its start.
    const season = seasonOf(e);
    if (season?.phase !== 'cancelled' || PERSON_EVENTS.includes(e.type)) return true;
    if (said.has(season.id)) return false;
    said.add(season.id);
    return true;
  });
  if (card.kind !== 'season' || events.length === 0) return null;
  return (
    <div className="flex flex-col gap-3">
      {events.map((event) => {
        const season = seasonOf(event) ?? null;
        const stage = field(event.data, 'stage');
        if (event.type === 'season_stage_recap') {
          return typeof stage === 'number' ? (
            <StageRecap key={event.id} card={card} season={season} stage={stage} />
          ) : null;
        }
        return (
          <SeasonLine
            key={event.id}
            event={event}
            card={card}
            season={season}
            onOpenSetup={onOpenSetup}
          />
        );
      })}
    </div>
  );
}

function SeasonLine({
  event,
  card,
  season,
  onOpenSetup,
}: {
  event: FeedEvent;
  card: FeedCard;
  season: Season | null;
  onOpenSetup: (seasonId: string) => void;
}) {
  const [today] = useState(goalTodayKey);
  const lookup = useMemberLookup(card.groupId);
  const metrics = useGoalMetrics().data ?? [];
  const name = season ? `„${season.name}“` : 'Die Saison';
  const cancelled = season?.phase === 'cancelled';

  let title: string;
  let detail: string | null = null;
  if (event.type === 'season_announced') {
    title = cancelled ? `Saison ${name} abgesagt` : `Neue Saison ${name}`;
    if (season && !cancelled) {
      detail = `${formatGoalPeriod(season.startsOn, season.endsOn, today)} · ${
        season.phase === 'announced'
          ? `Einrichten ab ${formatGoalDay(season.setupOpensOn, today)}`
          : season.phase === 'setup'
            ? 'Jetzt Ziele einrichten'
            : `${String(season.participantCount)} dabei`
      }`;
    }
  } else if (event.type === 'season_started') {
    title = cancelled ? `Saison ${name} abgesagt` : `${name} hat begonnen`;
    if (!cancelled) detail = 'Die ersten drei Tage bleiben die Saisonziele noch änderbar.';
  } else if (event.type === 'season_habit_changed') {
    const habitName = field(event.data, 'name');
    const stage = field(event.data, 'stage');
    const owner = lookup(card.actorId);
    title = `${owner?.displayName ?? 'Jemand'} hat ein Saison-Habit angepasst`;
    detail =
      [
        typeof habitName === 'string' ? habitName : null,
        'Neue Regel ab heute',
        typeof stage === 'number' ? `Etappe ${String(stage)}` : null,
        cancelled ? 'Saison abgesagt' : null,
      ]
        .filter(Boolean)
        .join(' · ') || null;
  } else if (event.type === 'season_goal_adjusted') {
    const stage = field(event.data, 'stage');
    const owner = lookup(card.actorId);
    const metric = metrics.find((m) => m.key === field(event.data, 'metric'))?.label;
    title = `${owner?.displayName ?? 'Jemand'} hat ein Saisonziel angepasst`;
    detail =
      [
        metric,
        typeof stage === 'number' ? `ab Etappe ${String(stage)}` : null,
        cancelled ? 'Saison abgesagt' : null,
      ]
        .filter(Boolean)
        .join(' · ') || null;
  } else {
    const ownerId = field(event.data, 'ownerId');
    const owner = typeof ownerId === 'string' ? lookup(ownerId) : undefined;
    const metric = metrics.find((m) => m.key === field(event.data, 'metric'))?.label;
    title = `Saisonziel von ${owner?.displayName ?? 'jemandem'} korrigiert`;
    detail = [metric, cancelled ? 'Saison abgesagt' : null].filter(Boolean).join(' · ') || null;
  }

  const canSetUp =
    event.type === 'season_announced' &&
    season !== null &&
    canEditMySeasonGoals(season) &&
    season.me?.readyAt === null;

  return (
    <div className="flex items-center gap-3">
      <div className="flex min-w-0 flex-1 flex-col">
        <p className={cancelled ? 'text-body text-text-muted' : 'text-body font-semibold'}>
          {title}
        </p>
        {detail && <p className="text-footnote text-text-muted">{detail}</p>}
      </div>
      {canSetUp && (
        <Button
          variant="tinted"
          className="shrink-0"
          onClick={() => {
            onOpenSetup(season.id);
          }}
        >
          Einrichten
        </Button>
      )}
    </div>
  );
}

/**
 * A participant's recap of a stage: "Etappe 1 geschafft" (or calmly "beendet"), a line per
 * season goal – stage target reached or not, the figures where they are shared – and the
 * habits' quota in the stage. Read from season_stage_recap, masked as for everyone.
 */
function StageRecap({
  card,
  season,
  stage,
}: {
  card: FeedCard;
  season: Season | null;
  stage: number;
}) {
  const recap = useSeasonStageRecap(
    season ? { seasonId: season.id, userId: card.actorId, stage } : null,
  );
  const data = recap.data;
  if (!season || !data || (data.goals.length === 0 && !data.habits)) {
    return recap.isPending && season ? <div className="min-h-tap" aria-hidden /> : null;
  }
  const shown = data.goals.slice(0, RECAP_GOALS);
  const more = data.goals.length - shown.length;
  return (
    <div className="flex flex-col gap-2">
      <div className="flex flex-col">
        <p className="text-body font-semibold">{stageRecapTitle(stage, data)}</p>
        <p className="text-footnote text-text-muted">„{season.name}“</p>
      </div>
      {shown.length > 0 && (
        <ul className="flex flex-col gap-1.5">
          {shown.map((goal) => {
            const figures = stageRecapFigures(goal);
            return (
              <li key={goal.goalId} className="flex items-baseline gap-3">
                <span className="flex min-w-0 flex-1 flex-col">
                  <span className="truncate text-subhead">{goalTitle(goal)}</span>
                  {figures && (
                    <span className="truncate text-footnote text-text-muted tabular-nums">
                      {figures}
                    </span>
                  )}
                </span>
                <span
                  className={cn(
                    'flex shrink-0 items-center gap-1 text-footnote',
                    goal.reached ? 'text-text' : 'text-text-muted',
                  )}
                >
                  {goal.reached && <CheckIcon aria-hidden className="text-accent" />}
                  {stageRecapState(goal)}
                </span>
              </li>
            );
          })}
        </ul>
      )}
      {(more > 0 || data.habits) && (
        <p className="text-footnote text-text-muted tabular-nums">
          {[
            more > 0 ? `und ${String(more)} ${more === 1 ? 'weiteres' : 'weitere'}` : null,
            data.habits ? stageRecapHabitsText(data.habits) : null,
          ]
            .filter(Boolean)
            .join(' · ')}
        </p>
      )}
    </div>
  );
}
