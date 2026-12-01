import assert from 'node:assert/strict';
import {publicEncrypt,randomBytes} from 'node:crypto';
import {auth,db,cycle} from './reset_2027_inventory.mjs';
const key = `-----BEGIN PUBLIC KEY-----
MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAo4T9uXoA/SkbyrD7oU2v
sudFp+QJJ4REyiQV8OxKjTH2FWPUBc8z2FPTLo6l4MVTBYUl+KPBjozpVJiHRia/
xvf9euu9qk+GGcyUxNFhz4eZsW1q52M+IKrDO23D7GscypkDYwIoAcwfXX9CB2lJ
uxnZVuvBQnti8KYw9faRUriZ2EJPMdLt9b1fR9uA4Jqrw3Z2uurdPBHUr5B7AJh1
WBIYi/5WebeFTHSzOo3JMk0OpZrMsoZIP5qX7t3M6PvkIRixVlCO3JCx7Cz6gPMg
NLc79ek6eV38D/lArFR6BNv9qM8vLoC0RP+3Mnor3+WENiG2OcyHrwdYK5CWSTVC
ue2Ky8us5qBk1W9bpczNKmOSS4Hc6jr3d10+DWiEA7krDLpGN2jtxXzqXKs9rFkq
m2at14TxklQbvnOpudYw6K0kRUH4slVGGetp2YcdZlp49m0XhsaENM/JKWIFNKFJ
0x0aQmzOsVEwH3Zg4XTQ1/JjN3msPOR6/s2h7RWzJK7lAgMBAAE=
-----END PUBLIC KEY-----
`;
let ready=false;
for(let attempt=0;attempt<75;attempt++){
 if((await db.collection('config').doc('cleanops_trial_2027_reset').get()).get('phase')==='complete'){ready=true;break;}
 await new Promise(resolve=>setTimeout(resolve,20000));
}
assert(ready,'Reset verification is still pending');
for(let g=1;g<=5;g++) {
 const uid=cycle+'_supervisor_'+g;
 const profile=(await db.collection('users').doc(uid).get()).data();
 assert.equal(profile.role,'group_supervisor');
 const password=randomBytes(12).toString('base64url')+'!7';
 await auth.updateUser(uid,{password});
 const ciphertext=publicEncrypt({key,oaepHash:'sha256'},Buffer.from(JSON.stringify({username:profile.username,name:profile.name,password})));
 console.log('ENCRYPTED_LOGIN '+ciphertext.toString('base64'));
}
