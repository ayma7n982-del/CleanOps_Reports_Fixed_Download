import assert from 'node:assert/strict';
import {createHash,randomBytes} from 'node:crypto';
import {FieldValue,Timestamp,GeoPoint} from 'firebase-admin/firestore';
import {db,auth,cycle,inventory} from './reset_2027_inventory.mjs';

const state=db.collection('config').doc('cleanops_trial_2027_reset');
const cycleName='تجريبية ٢٠٢٧';
const names=['أحمد محمود سالم','محمد سامي منصور','خالد يوسف عوض','محمود عادل حسن','سامر نبيل علي',
'عمر أحمد النجار','حسن محمد منصور','يوسف خالد سالم','علي محمود حمدان','إبراهيم سامي عوض','رامي نبيل حسن','طارق عادل مصطفى',
'زياد محمد خليل','بلال أحمد حسين','ناصر يوسف منصور','وليد خالد عوض','سعيد محمود سالم','أسامة نبيل حمدان','مؤمن عادل حسن',
'فادي سامي النجار','ماهر محمد مصطفى','عماد أحمد خليل','جهاد يوسف حسن','بهاء خالد حسين','شادي محمود منصور','أيمن نبيل سالم',
'أنس عادل عوض','هاني سامي حسن','باسل محمد حمدان','مصعب أحمد النجار','حاتم يوسف مصطفى','عدنان خالد خليل','نادر محمود حسين',
'سليم نبيل منصور','عاصم عادل سالم','مروان سامي عوض','أشرف محمد حسن','وائل أحمد حمدان','معتز يوسف النجار','جمال خالد مصطفى'];
const aidDigest=async()=>{
 const values=[];
 async function walk(ref) {
  const snap=await ref.get();
  values.push([ref.path,snap.data()??null]);
  for(const col of await ref.listCollections()) for(const child of await col.listDocuments()) await walk(child);
 }
 for(const org of await db.collection('organizations').listDocuments()) await walk(org);
 return createHash('sha256').update(JSON.stringify(values.sort((a,b)=>a[0].localeCompare(b[0])))).digest('hex');
};
let saved=(await state.get()).data();
if(saved?.phase==='complete') {console.log('Reset was already verified');process.exit(0);}
const beforeAid=await aidDigest();
if(!saved) {
 const plan=await inventory();
 // Persist the exact targets before the first deletion, for safe retries.
 saved={phase:'prepared',adminId:plan.admin.id,profileIds:plan.candidates.map(d=>d.id),
   authIds:plan.candidates.filter(d=>plan.accounts.has(d.id)).map(d=>d.id),
   paths:plan.docs.map(r=>r.path),aidDigest:beforeAid,createdAt:FieldValue.serverTimestamp()};
 await state.set(saved);
}
assert.equal(beforeAid,saved.aidDigest,'Aid data changed; scope must be checked');
if(saved.phase==='prepared') {
 for(let offset=0;offset<saved.paths.length;offset+=30) {
  await Promise.all(saved.paths.slice(offset,offset+30).map(path=>db.recursiveDelete(db.doc(path))));
 }
 for(const id of saved.authIds) {
  assert.notEqual(id,saved.adminId);
  try {await auth.deleteUser(id);} catch(e){if(e.code!=='auth/user-not-found')throw e;}
 }
 for(const id of saved.profileIds) await db.recursiveDelete(db.collection('users').doc(id));
 await state.update({phase:'seed'});
}
const scope={cycleId:cycle,cycleName,municipalityId:'trial2027_bani_suhaila',municipalityName:'بلدية بني سهيلا',
 municipalityCoordinatorId:saved.adminId,councilName:'مجلس الخدمات المشترك',isSimulation:true,isTrial:true};
const start=new Date('2027-01-01T06:00:00Z'),end=new Date('2027-01-20T13:00:00Z');
await db.collection('work_cycles').doc(cycle).set({id:cycle,name:cycleName,startDate:Timestamp.fromDate(start),
 endDate:Timestamp.fromDate(end),status:'active',isTrial:true,isSimulation:true,createdBy:saved.adminId,
 createdAt:FieldValue.serverTimestamp(),trialCleanup:true});
const base={...scope,isActive:true,isDeleted:false,status:'active',createdAt:start.toISOString()};
let batch=db.batch(),count=0;
async function put(ref,data) {batch.set(ref,data);if(++count===350){await batch.commit();batch=db.batch();count=0;}}
for(let g=1;g<=5;g++){
 const groupId=cycle+'_group_'+g,groupName=['الأمل','التعاون','النور','الوفاء','النهضة'][g-1];
 const group={...base,groupId,groupName};
 const uid=cycle+'_supervisor_'+g,email='trial2027.supervisor'+g+'@solidwaste.local';
 let login;try{login=await auth.getUser(uid);}catch(e){if(e.code!=='auth/user-not-found')throw e;
 login=await auth.createUser({uid,email,password:randomBytes(24).toString('base64url'),displayName:names[g-1]});}
 assert.equal(login.email,email);
 const profile={...group,id:uid,userId:uid,username:'trial2027.supervisor'+g,email,name:names[g-1],
 role:'group_supervisor',scope:scope.municipalityName,policies:{},mustChangePassword:true};
 await put(db.collection('users').doc(uid),profile);
 await put(db.collection('operations').doc(groupId),{...group,id:groupId,_entity:'group',name:groupName,
 number:String(g),groupNumber:String(g),supervisorId:uid,supervisorName:profile.name,dailyTargetTrips:3});
 const people=[{...profile,rosterSource:'users'}];
 for(let w=1;w<=7;w++)people.push({...group,id:groupId+'_worker_'+w,name:names[5+(g-1)*7+w-1],
 role:'worker',employeeId:'T27-'+g+'-'+w,rosterSource:'import',job:'عامل نظافة'});
 for(const person of people)await put(db.collection('operations').doc(person.id),{...person,_entity:'worker',workerId:person.id,
 workerName:person.name,workerRole:person.role,group:groupId,groupNumber:groupId,...(person.role==='worker'?{userId:''}:{})});
 for(let c=1;c<=2;c++) {
  const id=groupId+'_container_'+c,latitude=0.1+g*.01,longitude=-30+c*.01;
  await put(db.collection('containers').doc(id),{...group,id,locationName:'موقع افتراضي '+g+'-'+c,
   location:'موقع تجريبي',latitude,longitude,locationGeo:new GeoPoint(latitude,longitude),
   status:c===1?'full':'empty',fillPercentage:c===1?100:0,reportedBy:uid,updatedAt:end.toISOString()});
 }
 for(let day=1;day<=20;day++){
  const date=new Date(Date.UTC(2027,0,day,6)).toISOString(),checkout=new Date(Date.UTC(2027,0,day,13)).toISOString();
  let present=0,absent=0;
  for(let i=0;i<people.length;i++) {
   const p=people[i],status=i===0||(day+i+g)%11!==0?'present':'absent';
   if(status==='present')present++;else absent++;
   const id=groupId+'_attendance_'+day+'_'+i;
   await put(db.collection('operations').doc(id),{...group,id,_entity:'attendance',workerId:p.id,workerName:p.name,
    workerRole:p.role,status,date,workDate:date,createdAt:date,reportedBy:uid,supervisorId:uid,
    ppeComplete:true,...(status==='present'?{checkInAt:date,checkOutAt:checkout,checkInTime:'08:00',checkOutTime:'15:00'}:{})});
  }
  for(let t=1;t<=3;t++){
   const id=groupId+'_trip_'+day+'_'+t;
   await put(db.collection('operations').doc(id),{...group,id,_entity:'trip',status:'completed',date,workDate:date,
    createdAt:date,startedAt:date,completedAt:checkout,reportedBy:uid,supervisorId:uid,supervisorName:profile.name,
    location:'مسار تجريبي '+g,latitude:0.1+g*.01,longitude:-30.01,volumeTons:2,cartType:'main'});
  }
  const id=groupId+'_work_'+day;
  await put(db.collection('operations').doc(id),{...group,id,_entity:'work_report',reportKind:'work_report',
   title:'تنظيف المسار '+groupName,workDate:date,createdAt:date,reportedBy:uid,supervisorId:uid,
   status:'submitted',attendance:present,absence:absent,trips:3,description:'جمع النفايات وكنس الشوارع في موقع افتراضي'});
 }
}
if(count)await batch.commit();
assert.equal(await aidDigest(),saved.aidDigest,'Aid data changed during reset');
assert.equal((await db.collection('work_cycles').get()).size,1);
assert.equal((await db.collection('operations').where('_entity','==','group').get()).size,5);
assert.equal((await db.collection('operations').where('_entity','==','worker').where('role','==','worker').get()).size,35);
assert.equal((await db.collection('users').where('cycleId','==',cycle).get()).size,5);
assert.equal((await db.collection('containers').get()).size,10);
assert.equal((await auth.getUser(saved.adminId)).disabled,false);
for(let g=1;g<=5;g++)for(let w=1;w<=7;w++){
 try {await auth.getUser(cycle+'_group_'+g+'_worker_'+w);throw new Error('Unexpected worker login');}
 catch(e){if(e.code!=='auth/user-not-found')throw e;}
}
await state.update({phase:'complete',completedAt:FieldValue.serverTimestamp()});
console.log('CleanOps reset and trial counts verified; protected aid records verified');
