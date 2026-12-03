import { motion } from 'motion/react';
import { Outlet, ScrollRestoration, useLocation, useNavigate } from 'react-router';
import { AppBadgeSync } from '@/features/notifications';
import { useActiveWorkout, WorkoutMiniBar } from '@/features/training';
import { fade } from '@/shared/design-tokens';
import { useTodayKey } from '@/shared/lib';
import { Toaster } from '@/shared/ui';
import { paths } from '../paths';
import { PillNav } from './PillNav';
import { ActiveWorkoutSync } from './ActiveWorkoutSync';
import { GoalsSync } from './GoalsSync';
import { PushTargetHandler } from './PushTargetHandler';
import { RealtimeSync } from './RealtimeSync';

export function AppShell() {
  const location = useLocation();
  const navigate = useNavigate();
  // The workout screen (live or editing) covers everything, navigation included.
  const fullScreen =
    location.pathname === paths.liveWorkout ||
    location.pathname.startsWith(paths.editWorkout.replace(':workoutId', ''));
  const workoutRunning = Boolean(useActiveWorkout().data);
  // Screens read "today" once when they open. A new day starts them afresh, so nothing is
  // entered for yesterday in an app left open overnight. A workout screen stays as it is.
  const today = useTodayKey();

  return (
    <div className="min-h-dvh">
      <motion.main
        key={fullScreen ? location.pathname : `${location.pathname}:${today}`}
        className={fullScreen ? undefined : 'pb-nav-clearance'}
        initial={{ opacity: 0, y: 8 }}
        animate={{ opacity: 1, y: 0 }}
        transition={fade.base}
      >
        <Outlet />
        {/* Room for the mini bar of a running workout. */}
        {!fullScreen && workoutRunning && <div aria-hidden className="h-tap" />}
      </motion.main>
      {!fullScreen && (
        <PillNav
          top={
            workoutRunning ? (
              <WorkoutMiniBar onOpen={() => void navigate(paths.liveWorkout)} />
            ) : undefined
          }
        />
      )}
      <Toaster />
      {/* New tabs start at the top; going back restores the previous position. */}
      <ScrollRestoration />
      <AppBadgeSync />
      <RealtimeSync />
      <PushTargetHandler />
      <ActiveWorkoutSync />
      <GoalsSync />
    </div>
  );
}
