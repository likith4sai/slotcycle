begin;
select plan(5);
select has_schema('api', 'API schema exists');
select has_schema('private', 'Internal schema exists');
select ok(not has_schema_privilege('anon', 'private', 'USAGE'), 'Visitors cannot use private schema');
select ok(not has_schema_privilege('authenticated', 'private', 'USAGE'), 'No direct private schema access at baseline');
select ok(not has_schema_privilege('authenticated', 'api', 'CREATE'), 'No client object creation');
select * from finish();
rollback;
