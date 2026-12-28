// 两个表格分别覆盖原始行、聚合行。使用虚构数据，不接触个人课表。
const studyCsv = '''星期,高数,英语,备注
周一,45,30,内部甲
周二,60,0,内部乙
周三,75,,内部丙
周四,30,55,内部丁
周五,90,45,周五隐列7281''';

const gradeCsv = '''班级,成绩,学号
1.10,72,0001
1.1,90,0002
1.10,缺考,0003
1.1,0,0004
1.10,88,0005
1.1,60,0006''';

const studyPrompt = '把一周的高数和英语自习分钟画成分组柱状图，空白留空，0 保留，备注不用展示。';
const gradePrompt = '按班级比较平均分。1.10 和 1.1 是两个班，缺考不计入，零分要算。';
const studyFigure =
    '<chart type="bar" title="一周自习时间" data={file_table} x="星期" series={["高数","英语"]} unit="分钟"/>';
const gradeFigure =
    '<chart type="bar" title="分班均分" data={file_table} x="班级" series={["成绩"]} unit="分"/>';
const gradeArgs = {
  'file': 1,
  'group': 1,
  'columns': [2],
  'numericColumns': [2],
  'agg': 'mean',
};
