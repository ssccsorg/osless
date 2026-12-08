import { registerMemberPanel, type MemberPanelProps } from '@ssccsorg/skene-frame/lib/member-panels';
import { LABEL, TITLE } from '@ssccsorg/skene-ui';

/**
 * A member opened on a board of records: what the place stated about it, and nothing that would drive it.
 *
 * The frame's own detail moves a unit on the ground and takes a branch, which is a cockpit's work. A record is read,
 * not driven, so this panel shows the address and the declared facts and offers no control.
 */
function RecordMember({ unit, place }: MemberPanelProps) {
  const facts = place.units?.[unit.id]?.attributes?.facts ?? [];
  return (
    <div className="flex flex-col gap-2 px-3 py-2 text-[11.5px]">
      <div className="flex items-center gap-2">
        <span className={TITLE}>{unit.label ?? unit.id}</span>
        <span className="ml-auto text-muted-foreground tabular-nums">
          {unit.written ? `${unit.written} written` : facts.length ? null : 'no record'}
        </span>
      </div>
      <div className="flex items-center gap-2">
        <span className={LABEL}>address</span>
        <span className="font-mono break-all">{unit.id}</span>
      </div>
      {facts.map((fact) => (
        <div key={fact.label} className="flex flex-col gap-0.5">
          <span className={LABEL}>{fact.label}</span>
          <span className="break-words">{fact.value}</span>
        </div>
      ))}
    </div>
  );
}

registerMemberPanel({ key: 'osless-record', label: 'Record', View: RecordMember });
