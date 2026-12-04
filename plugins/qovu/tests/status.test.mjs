import test from 'node:test';
import assert from 'node:assert/strict';
import {versionInfo,tunnelInfo} from '../src/status.mjs';

test('version projects only non-secret fields',()=>{
 assert.deepEqual(versionInfo({model:'Giga',title:'5.2 Beta 4',serial:'secret',mac:'secret'}),{model:'Giga',firmware:'5.2 Beta 4'});
});
test('interface up is not gRPC availability',()=>{
 const data=tunnelInfo({OpkgTun0:{state:'up',link:'up',address:'10.0.1.3'}});
 assert.equal(data.label,'Интерфейс поднят'); assert.equal(data.address,'10.0.1.3'); assert.equal(data.grpc,undefined);
});
test('missing interface',()=>assert.equal(tunnelInfo({Bridge0:{state:'up'}}).label,'Не найден в NDM'));
test('down interface',()=>assert.equal(tunnelInfo({OpkgTun0:{state:'up',link:'down'}}).tone,'warn'));
test('array and wrapped formats',()=>assert.equal(tunnelInfo({interface:[{id:'OpkgTun0',state:'up',link:'up'}]}).tone,'ok'));
test('device errors and malformed data are not missing interfaces',()=>{
 for(const value of [null,[],{unexpected:42},{status:[{status:'error',message:'secret'}]}]) assert.throws(()=>tunnelInfo(value));
});
