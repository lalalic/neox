import type {RESTAction} from '../services/pairedREST';
type Base={id:string;title:string;symbol:string;testID:string};
export type ConnectorActionEntry=(Base & {kind:'native';accessibilityLabel:string})
  | (Base & {kind:'rest';request:RESTAction});
export const connectorActions=[
  {kind:'native',id:'createVlog',title:'Create Vlog',symbol:'film.stack',
    testID:'connectorCreateVlog',accessibilityLabel:'Create a vlog using the native Photos workflow'},
  {kind:'rest',id:'getPersonalSignInCode',title:'Get A Sign-In Code',symbol:'key',
    testID:'connectorGetPersonalSignInCode',request:{method:'POST',route:'/get-code'}},
] as const satisfies readonly ConnectorActionEntry[];
export const getPersonalSignInCode=connectorActions[1];
