import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {cert, initializeApp} from 'firebase-admin/app';
import {getFirestore} from 'firebase-admin/firestore';
import {getAuth} from 'firebase-admin/auth';

const credential = JSON.parse(process.env.FIREBASE_SERVICE_ACCOUNT);
assert.equal(credential.project_id, 'nrc-aid');
initializeApp({credential:cert(credential),projectId:'nrc-aid'});
export const db = getFirestore(), auth = getAuth();
export const cycle = 'cleanops_trial_2027';
export const roots = ['operations','work_cycles','cycles','containers','dumpsites','equipment','trips','messages','scheduled_messages','external_messages','external_message_limits','admin_requests','user_provisioning_requests','audit','ai_state','strategic_decisions','temporary_assignments','strategic_plans'];
const roles = new Set(['donor_manager','jsc_coordinator','municipality_coordinator','group_supervisor','worker']);
const norm = x => String(x ?? '').trim().toLowerCase();
export async function inventory() {
  const users = await db.collection('users').get();
  const admins = users.docs.filter(d => norm(d.get('username'))==='admin');
  assert.equal(admins.length,1);
  const [admin] = admins;
  assert.equal(admin.get('role'),'donor_manager');
  assert.equal(admin.get('isActive'),true);
  const account = await auth.getUser(admin.id);
  assert.equal(norm(account.email),norm(admin.get('email')));
  assert.equal(account.disabled,false);
  const protectedValues = new Set([norm(admin.id),norm(account.email)]);
  const orgs = await db.collection('organizations').listDocuments();
  assert(orgs.some(ref=>ref.id==='nrc-aid'));
  for(const org of orgs) {
    for(const name of ['users','employees','delegates']) {
      const snap = await org.collection(name).get();
      if(org.id==='nrc-aid' && name==='users') assert(snap.size>0);
      for(const doc of snap.docs) {
        for(const value of [doc.id,...Object.values(doc.data())]) {
          if(typeof value==='string' && value.trim()) protectedValues.add(norm(value));
        }
      }
    }
  }
  const accounts = new Map();
  let token;
  do {
    const page=await auth.listUsers(1000,token);
    for(const u of page.users) accounts.set(u.uid,u);
    token=page.pageToken;
  } while(token);
  const candidates = users.docs.filter(d=>{
    if(!roles.has(d.get('role'))) return false;
    const a=accounts.get(d.id);
    if([d.id,d.get('email'),d.get('username'),a?.email].some(v=>v && protectedValues.has(norm(v)))) return false;
    // A non-project email may also be used by another application.
    return !a || norm(a.email).endsWith('@solidwaste.local');
  });
  const docs=[];
  for(const name of roots) {
    const refs=await db.collection(name).listDocuments();
    docs.push(...refs);
  }
  const targets=candidates.map(d=>d.id).sort();
  const fingerprint=createHash('sha256').update(JSON.stringify([admin.id,targets,docs.map(r=>r.path).sort()])).digest('hex');
  return {admin,accounts,candidates,docs,fingerprint};
}
if(process.argv[1]?.endsWith('reset_2027_inventory.mjs')) {
  await inventory();
  console.log('Scoped inventory verification passed');
}
