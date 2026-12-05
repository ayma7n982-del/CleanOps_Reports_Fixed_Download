// Pure helpers used only after the existing role/scope/lifecycle checks succeed.
export function reportDay(now: Date): string {
  const parts = new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Asia/Hebron', year: 'numeric', month: '2-digit', day: '2-digit',
  }).formatToParts(now);
  const part = (name: string) => parts.find(p => p.type === name)!.value;
  return `${part('year')}${part('month')}${part('day')}`;
}
export function officialNumber(day: string, previous: unknown): {number: string; sequence: number} {
  if (!/^\d{8}$/.test(day) || (previous !== undefined &&
      (!Number.isSafeInteger(previous) || Number(previous) < 0))) throw new Error('Invalid report counter');
  const sequence = Number(previous ?? 0) + 1;
  if (!Number.isSafeInteger(sequence)) throw new Error('Report sequence exhausted');
  return {number: `${day}-${String(sequence).padStart(6, '0')}`, sequence};
}
export function freezeWorkReport(report: Record<string, unknown>): Record<string, unknown> {
  const keys = ['workDate','groupId','groupName','shift','cycleId','cycleName',
    'municipalityName','councilName','reporterName','reportedBy',
    'workTasks','completedWork','workLocations','containerStatus','landfillStatus','problems','suggestions',
    'attendance','absence','specialLeave','sickLeave','otherAbsence','trips','countsMode','sourceSnapshot','photos','attachments'];
  return Object.fromEntries(keys.filter(key => report[key] !== undefined).map(key => [key, report[key]]));
}
