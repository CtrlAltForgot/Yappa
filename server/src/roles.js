'use strict';

// Server roles and what each may do.
//
// Every account has one role, stored in users.role. Three are built in:
// owner (exactly one account, set when the server is first claimed), admin
// and member. A role carries a set of permissions, and route handlers ask
// hasPermission() instead of comparing role names, so custom roles can later
// be added by giving them their own permission sets (and per-category or
// per-channel overrides) without touching the checks again.
//
// The owner holds every permission. Some powers are never granted to any
// other role: see OWNER_ONLY_PERMISSIONS.

const PERMISSIONS = Object.freeze([
  // Server name, icon, banner, storage and retention settings, member rules.
  'manageServer',
  // Create, edit, delete and rearrange channels and categories.
  'manageChannels',
  // Kick, ban and unban accounts with a lower role.
  'manageMembers',
  // Bulk-clear messages with /clear.
  'manageMessages',
  // Calendar settings, and edit or delete any event.
  'manageCalendar',
  // DJ settings and playback controls; not bound by the per-person queue limit.
  'manageDj',
  // Shared files settings, and rename, move or delete anything in it.
  'manageFiles',
  // Text to speech settings, voices, and whose messages are not read aloud.
  'manageTts',
  // Disconnect someone from a call, and server mute or server deafen them.
  'moderateVoice',
  // Agents area settings; rename or remove any agent, delete agent rooms.
  'manageAgents',
  // Watch settings; control the shared video when members may not.
  'manageWatch',
]);

// Held by the owner alone and not assignable to a role.
const OWNER_ONLY_PERMISSIONS = Object.freeze([
  // Change another account's role.
  'manageRoles',
  // Install backend updates and change automatic updating.
  'manageUpdates',
]);

const ROLES = Object.freeze({
  owner: Object.freeze({
    key: 'owner',
    name: 'Owner',
    rank: 100,
    assignable: false,
    permissions: Object.freeze([...PERMISSIONS, ...OWNER_ONLY_PERMISSIONS]),
  }),
  admin: Object.freeze({
    key: 'admin',
    name: 'Admin',
    rank: 50,
    assignable: true,
    permissions: PERMISSIONS,
  }),
  member: Object.freeze({
    key: 'member',
    name: 'Member',
    rank: 0,
    assignable: true,
    permissions: Object.freeze([]),
  }),
});

// An unknown role name (for example one written by a newer server before a
// downgrade) is treated as a plain member.
function roleFor(roleKey) {
  const key = String(roleKey || '');
  return Object.prototype.hasOwnProperty.call(ROLES, key)
    ? ROLES[key]
    : ROLES.member;
}

function isOwner(user) {
  return user?.role === 'owner';
}

function hasPermission(user, permission) {
  if (!user) return false;
  return roleFor(user.role).permissions.includes(permission);
}

// Whether actor may kick, ban or otherwise act on target: only on a strictly
// lower role, so admins cannot remove each other or the owner.
function outranks(actor, target) {
  return roleFor(actor?.role).rank > roleFor(target?.role).rank;
}

// App areas (calendar, files, DJ) keep "who may view / add" lists that name
// owner and member. Anyone who is not the owner counts as a member there;
// managers of the area get in through their permission instead.
function accessRole(user) {
  return isOwner(user) ? 'owner' : 'member';
}

function isAssignableRole(roleKey) {
  const key = String(roleKey || '');
  return (
    Object.prototype.hasOwnProperty.call(ROLES, key) && ROLES[key].assignable
  );
}

// The permission block sent to a client about its own account. The older
// flag names stay so clients from before roles keep working.
function permissionsFor(user) {
  const can = (permission) => hasPermission(user, permission);
  return {
    role: roleFor(user?.role).key,
    isOwner: isOwner(user),
    canManageServer: can('manageServer'),
    canManageChannels: can('manageChannels'),
    canManageInvites: can('manageServer'),
    canManageBranding: can('manageServer'),
    canManageMedia: can('manageServer'),
    canManageMembers: can('manageMembers'),
    canManageMessages: can('manageMessages'),
    canManageCalendar: can('manageCalendar'),
    canManageDj: can('manageDj'),
    canManageFiles: can('manageFiles'),
    canManageTts: can('manageTts'),
    canModerateVoice: can('moderateVoice'),
    canManageAgents: can('manageAgents'),
    canManageWatch: can('manageWatch'),
    canManageRoles: can('manageRoles'),
    canManageUpdates: can('manageUpdates'),
  };
}

function describeRoles() {
  return Object.values(ROLES)
    .sort((a, b) => b.rank - a.rank)
    .map((role) => ({
      key: role.key,
      name: role.name,
      rank: role.rank,
      assignable: role.assignable,
      permissions: [...role.permissions],
    }));
}

module.exports = {
  PERMISSIONS,
  OWNER_ONLY_PERMISSIONS,
  ROLES,
  roleFor,
  isOwner,
  hasPermission,
  outranks,
  accessRole,
  isAssignableRole,
  permissionsFor,
  describeRoles,
};
