# 第三方声明

## moonplacement

MoonClockSync 的 CSV 解析状态机最初改编自 [huahai29/moonplacement](https://github.com/huahai29/moonplacement)，现已扩展为分块解析。改编范围为 CSV 字段和记录处理，未引入焊盘面积或贴装判定算法。以下保留上游的版权与许可文本。

```text
MIT License

Copyright (c) 2026 huahai29

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## 验证材料

IBL、RIPE Atlas、Android GNSS 与 PX4 公开录制供独立回放使用，原始录制未放入发布包。下载来源、复现步骤和各自的使用条件核对指引见 [IBL 回放](docs/实测记录.md)和[三设备回放](docs/三设备回放.md)、[网络授时回放](docs/网络授时回放.md)、[手机时钟回放](docs/手机时钟回放.md)与[外部时钟回放](docs/外部时钟回放.md)。使用原始数据时请遵循数据提供方的许可。
