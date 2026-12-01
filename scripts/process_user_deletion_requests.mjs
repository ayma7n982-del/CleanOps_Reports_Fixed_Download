import {initializeApp, cert, deleteApp} from 'firebase-admin/app';
import {getAuth} from 'firebase-admin/auth';
import {getFirestore, FieldValue} from 'firebase-admin/firestore';

const raw = process.env.FIREBASE_SERVICE_ACCOUNT;
if (!raw) throw new Error('FIREBASE_SERVICE_ACCOUNT is missing.');
const serviceAccount = JSON.parse(raw);
const projectId = process.env.FIREBASE_PROJECT_ID || serviceAccount.project_id;
if (!projectId) throw new Error('Firebase project ID is missing.');

const app = initializeApp({credential: cert(serviceAccount), projectId});
const auth = getAuth(app);
const db = getFirestore(app);

async function reject(ref, reason) {
  await ref.set({
    status: 'rejected',
    processedAt: FieldValue.serverTimestamp(),
    failureReason: reason,
  }, {merge: true});
}

let processed = 0;
let rejected = 0;

try {
  const snap = await db.collection('admin_requests')
    .where('status', '==', 'pending')
    .limit(100)
    .get();

  for (const requestDoc of snap.docs) {
    const request = requestDoc.data();
    if (request.type !== 'delete_user') continue;

    const actorId = String(request.requestedBy ?? '').trim();
    const targetId = String(request.targetUserId ?? '').trim();
    if (!actorId || !targetId || actorId === targetId) {
      await reject(requestDoc.ref, 'invalid_request');
      rejected++;
      continue;
    }

    const targetSnap = await db.collection('users').doc(targetId).get();
    if (!targetSnap.exists) {
      // A previously completed/partial cleanup is idempotently finalized.
      let authExists = true;
      try { await auth.getUser(targetId); } catch (error) {
        if (error?.code === 'auth/user-not-found') authExists = false;
        else throw error;
      }
      if (!authExists) {
        await requestDoc.ref.set({
          status: 'completed',
          processedAt: FieldValue.serverTimestamp(),
          targetUserId: targetId,
          alreadyAbsent: true,
        }, {merge: true});
        processed++;
        continue;
      }
      await reject(requestDoc.ref, 'target_profile_missing');
      rejected++;
      continue;
    }

    // Firestore Security Rules authorize the actor and target at creation time,
    // and clients cannot modify admin_requests afterwards. The worker only
    // requires the target to still carry the exact atomic deletion marker.
    const target = targetSnap.data() ?? {};
    const targetRole = String(target.role ?? '');
    const requestMatchesTarget =
      target.status === 'pending_deletion' &&
      target.isActive === false &&
      String(target.deletionRequestId ?? '') === requestDoc.id &&
      String(target.deletionRequestedBy ?? '') === actorId;

    if (!requestMatchesTarget) {
      await reject(requestDoc.ref, 'target_state_mismatch');
      rejected++;
      continue;
    }

    const operations = db.collection('operations');
    const [linked, canonical] = await Promise.all([
      operations.where('userId', '==', targetId).get(),
      operations.doc(targetId).get(),
    ]);
    const projections = new Map();
    for (const record of [...linked.docs, canonical]) {
      if (record.data()?._entity === 'worker') projections.set(record.id, record.ref);
    }
    const refs = [...projections.values()];
    for (let offset = 0; offset < refs.length; offset += 400) {
      const batch = db.batch();
      for (const ref of refs.slice(offset, offset + 400)) {
        batch.update(ref, { isActive: false, isDeleted: true, status: 'deleted',
          deletedAt: FieldValue.serverTimestamp() });
      }
      await batch.commit();
    }

    let deletedAuth = false;
    try {
      await auth.deleteUser(targetId);
      deletedAuth = true;
    } catch (error) {
      if (error?.code !== 'auth/user-not-found') throw error;
    }

    await db.runTransaction(async tx => {
      const latestRequest = await tx.get(requestDoc.ref);
      const latestTarget = await tx.get(targetSnap.ref);
      if (!latestRequest.exists || latestRequest.data()?.status !== 'pending') return;
      if (latestTarget.exists) tx.delete(targetSnap.ref);
      tx.set(requestDoc.ref, {
        status: 'completed',
        processedAt: FieldValue.serverTimestamp(),
        deletedAuth,
        deletedProfile: latestTarget.exists,
      }, {merge: true});
      const auditRef = db.collection('audit').doc();
      tx.set(auditRef, {
        actorId,
        operation: 'DELETE_USER_GITHUB_WORKER',
        targetId,
        before: {role: targetRole, pendingDeletion: true},
        after: {deletedAuth, deletedProfile: latestTarget.exists},
        createdAt: new Date().toISOString(),
        timestamp: FieldValue.serverTimestamp(),
        immutable: true,
      });
    });
    processed++;
    console.log(`Deleted managed user ${targetId} for request ${requestDoc.id}.`);
  }

  // This registry is server-owned. Only the approved disposable trial is eligible.
  const registry = db.collection('config').doc('cleanops_trial_2027_reset');
  const reset = (await registry.get()).data();
  const trialId = 'cleanops_trial_2027';
  if (reset?.phase === 'complete' && !(await db.collection('work_cycles').doc(trialId).get()).exists) {
    for (const collection of ['operations', 'containers', 'trips', 'equipment']) {
      const records = await db.collection(collection).where('cycleId', '==', trialId).get();
      for (const record of records.docs) {
        if (record.get('isSimulation') !== true) throw new Error('Trial cleanup encountered a non-trial record');
        await db.recursiveDelete(record.ref);
      }
    }
    const members = await db.collection('users').where('cycleId', '==', trialId).get();
    if (!members.empty) throw new Error('Trial account deletion is still pending');
    await registry.update({phase:'deleted', deletedAt:FieldValue.serverTimestamp()});
  }

  console.log(`Deletion worker complete. processed=${processed}, rejected=${rejected}`);
} finally {
  await deleteApp(app);
}
