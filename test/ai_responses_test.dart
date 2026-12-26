import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/completion.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'ai_loopback.dart';

const conflict = {
  'error': {
    'message': "On this model, function tools conflict with the requested 'reasoning_effort' in Chat Completions. ... check whether /v1/responses supports your model and settings.",
    'param': 'reasoning_effort', 'type':'invalid_request_error','code':null,
  }
};

Data done(List<Data> output) => {
  'status':'completed', 'output':output, 'model':'test',
  'usage':{
    'input_tokens':110,'output_tokens':20,
    'input_tokens_details':{'cached_tokens':90,'cache_write_tokens':12},
    'output_tokens_details':{'reasoning_tokens':15},
  }
};
Data message(String text,{String phase='final_answer'})=> {
  'type':'message', 'phase':phase, 'role':'assistant',
  'content':[{'type':'output_text','text':text}]
};
Data call(int i) => {
  'type':'function_call','id':'fc_$i','call_id':'call_$i','name':'calculate',
  'arguments':jsonEncode({'expr':{'op':'add','args':[i,2]}})
};
const thought = {
  'type':'reasoning','id':'rs_1','encrypted_content':'SECRET-BLOB',
  'summary':[{'type':'summary_text','text':'核对数字'}],
  'content':[{'type':'reasoning_text','text':'PRIVATE'}]
};
String sse(Data event) => 'data: ${jsonEncode(event)}\n\n';
void main(){
  late ModelLoopback server;
  late HttpClient client;
  late AgentRun run;
  late AiEndpoint e;
  var allowed=true;
  setUp(() async {
    server=await ModelLoopback.start();
    client=HttpOverrides.runWithHttpOverrides(HttpClient.new, LoopbackHttp());
    addTearDown(()=>client.close(force:true));
    e=(url:server.endpoint.url,model:'test',key:'local',effort:'low');
    run=AgentRun('responses')..start();
    run.adapter=ModelAdapter(e);
    addTearDown(run.finish);
    allowed=true;
  });
  Future<Completion> send()=>runAgent(client,e,LocalTerm.create('测试'),[
    {'role':'user','content':'帮我核算五加九'}
  ],budget:32000,run:run,onTool:(_){},update:(_){},stillActive:()=>true,
  memorySection:'授权内容',memoryCurrent:()=>allowed);
  void reply(Data body,{int status=200}){
    server.replies.add((res){res.statusCode=status;res.write(jsonEncode(body));});
  }
  void switchRoute()=>reply(conflict,status:400);

  test('中转明确拒绝，直接切一次，同根地址成功才记住',() async{
    switchRoute();
    reply(done([message('十四')]));
    final result=await send();
    expect(result.text,'十四');
    expect(server.paths,['/v1/chat/completions','/v1/responses']);
    final second=server.bodies.last;
    expect(second['reasoning'],{'effort':'low','summary':'auto'});
    expect(second['store'],false);
    expect(second['include'],['reasoning.encrypted_content']);
    for(final key in ['previous_response_id','prompt_cache_key','messages','stream_options','reasoning_effort']){
      expect(second.containsKey(key),false);
    }
    expect(second['tools'].first['name'],isNotNull);
    expect(second['parallel_tool_calls'],true);
    expect(run.adapter!.snapshot['responses'],true);
    expect(result.contextUsage,130);
    expect(result.cacheReadTokens,90);
    expect(result.cacheWriteTokens,12);
    expect(result.reportedUsage!.counts['reasoningTokens'],15);
  });
  test('中转没有 Responses，如实报错而且不记住',()async{
    switchRoute();reply({'error':{'message':'wrong route'}},status:404);
    await expectLater(send(),throwsA(isA<AiEndpointException>().having((x)=>x.statusCode,'status',404)));
    expect(server.paths,['/v1/chat/completions','/v1/responses']);
    expect(run.adapter!.snapshot['responses'],isNull);
  });

  test('工具并行按原顺序回传密文、进度与 call_id，摘要可见，私有内容不进入历史',()async{
    switchRoute();
    reply(done([thought,message('稍等',phase:'commentary'),call(1),call(2)]));
    reply(done([message('完成')]));
    final result=await send();
    expect(result.text,'完成');
    final input=server.bodies.last['input'] as List;
    final offset=input.indexWhere((m)=>m['type']=='reasoning');
    expect(offset,greaterThan(0));
    expect(input[offset]['encrypted_content'],'SECRET-BLOB');
    expect(input[offset+1]['phase'],'commentary');
    expect(input.skip(offset+2).take(4).map((m)=>m['call_id']),['call_1','call_2','call_1','call_2']);
    expect(jsonEncode(input),isNot(contains('PRIVATE')));
    expect(jsonEncode([run.metrics,run.adapter!.snapshot,result.toolHistory]),isNot(contains('SECRET-BLOB')));
  });
}
