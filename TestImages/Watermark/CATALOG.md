# 水印测试图总览

本目录汇总水印码回归测试图片。数据来源：各子目录实际文件与 `Watermark/manifest.json`。

文件由 `Scripts/organize_test_images.py` 自动生成，请勿手工维护路径表。

- 总览：载体图 2 张 + 实拍照片 53 张 + 二维码截图 5 张，共 **60 张**。
- 文件尺寸、SHA-256 与机器可读分类见 [`manifest.json`](manifest.json)。
- 校验命令见 [`../README.md`](../README.md)，全量水印回归脚本为 `Scripts/run_watermark_test_images.m`。

## 1、载体图（2 张）

| 图片 | 文件 | 尺寸 | 分类 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="Carrier/watermark_carrier.png" width="140" alt="Carrier/watermark_carrier.png"> | `Carrier/watermark_carrier.png` | 600×600 | `carrier` | 水印算法合成载体图，用于基础提取回归 |
| <img src="Carrier/watermark_carrier_jpeg80.jpg" width="140" alt="Carrier/watermark_carrier_jpeg80.jpg"> | `Carrier/watermark_carrier_jpeg80.jpg` | 600×600 | `carrier` | 水印算法合成载体图，用于基础提取回归 |

## 2、实拍照片（53 张）

| 图片 | 文件 | 尺寸 | 分类 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="Photos/00694C99-BC39-4E3E-8068-12E415B4861A.jpeg" width="140" alt="Photos/00694C99-BC39-4E3E-8068-12E415B4861A.jpeg"> | `Photos/00694C99-BC39-4E3E-8068-12E415B4861A.jpeg` | 992×744 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/0F0C55E4-A9FD-49F0-94B3-B586B97266B9_1_105_c.jpeg" width="140" alt="Photos/0F0C55E4-A9FD-49F0-94B3-B586B97266B9_1_105_c.jpeg"> | `Photos/0F0C55E4-A9FD-49F0-94B3-B586B97266B9_1_105_c.jpeg` | 1280×614 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/195F2C52-C48F-47B4-AB26-876D338F64EC_1_105_c.jpeg" width="140" alt="Photos/195F2C52-C48F-47B4-AB26-876D338F64EC_1_105_c.jpeg"> | `Photos/195F2C52-C48F-47B4-AB26-876D338F64EC_1_105_c.jpeg` | 1182×665 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/1F6686A2-1E2A-44C3-8DDE-51BDEAD2AB0A.jpeg" width="140" alt="Photos/1F6686A2-1E2A-44C3-8DDE-51BDEAD2AB0A.jpeg"> | `Photos/1F6686A2-1E2A-44C3-8DDE-51BDEAD2AB0A.jpeg` | 1872×4096 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/27839C0F-37A9-42AD-B9DA-9E9744C38F2A_1_105_c.jpeg" width="140" alt="Photos/27839C0F-37A9-42AD-B9DA-9E9744C38F2A_1_105_c.jpeg"> | `Photos/27839C0F-37A9-42AD-B9DA-9E9744C38F2A_1_105_c.jpeg` | 665×1182 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/28166407-1DCD-4F74-8663-3369FF68AC44.jpeg" width="140" alt="Photos/28166407-1DCD-4F74-8663-3369FF68AC44.jpeg"> | `Photos/28166407-1DCD-4F74-8663-3369FF68AC44.jpeg` | 800×450 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/3B986395-F3FF-4398-AFF4-C58AA6BB92F3_1_105_c.jpeg" width="140" alt="Photos/3B986395-F3FF-4398-AFF4-C58AA6BB92F3_1_105_c.jpeg"> | `Photos/3B986395-F3FF-4398-AFF4-C58AA6BB92F3_1_105_c.jpeg` | 768×1024 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/44F280FE-8DEF-4337-BB99-0E8BEC73D7AA.jpeg" width="140" alt="Photos/44F280FE-8DEF-4337-BB99-0E8BEC73D7AA.jpeg"> | `Photos/44F280FE-8DEF-4337-BB99-0E8BEC73D7AA.jpeg` | 750×1000 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/48133DBD-74A9-4A1B-AAEC-24BC7ECB4251.jpeg" width="140" alt="Photos/48133DBD-74A9-4A1B-AAEC-24BC7ECB4251.jpeg"> | `Photos/48133DBD-74A9-4A1B-AAEC-24BC7ECB4251.jpeg` | 532×400 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/51C34654-ED9B-4E43-B5AA-3DCD6B995D50.jpeg" width="140" alt="Photos/51C34654-ED9B-4E43-B5AA-3DCD6B995D50.jpeg"> | `Photos/51C34654-ED9B-4E43-B5AA-3DCD6B995D50.jpeg` | 1252×1000 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/54F70205-5F97-4FD7-ABC7-98D6ECBCB248_1_105_c.jpeg" width="140" alt="Photos/54F70205-5F97-4FD7-ABC7-98D6ECBCB248_1_105_c.jpeg"> | `Photos/54F70205-5F97-4FD7-ABC7-98D6ECBCB248_1_105_c.jpeg` | 768×1024 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/56EE8302-51BE-42DC-A5C2-8B9598317F87.jpeg" width="140" alt="Photos/56EE8302-51BE-42DC-A5C2-8B9598317F87.jpeg"> | `Photos/56EE8302-51BE-42DC-A5C2-8B9598317F87.jpeg` | 750×1000 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/5757127B-7866-4A36-A603-7D0DB0384239.jpeg" width="140" alt="Photos/5757127B-7866-4A36-A603-7D0DB0384239.jpeg"> | `Photos/5757127B-7866-4A36-A603-7D0DB0384239.jpeg` | 800×450 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/5C011657-28DF-4C97-AE71-FCDE2CD39279_1_105_c.jpeg" width="140" alt="Photos/5C011657-28DF-4C97-AE71-FCDE2CD39279_1_105_c.jpeg"> | `Photos/5C011657-28DF-4C97-AE71-FCDE2CD39279_1_105_c.jpeg` | 1280×614 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/5DD2AF7A-0FD4-4F22-A8A6-1B0F71A75042.jpeg" width="140" alt="Photos/5DD2AF7A-0FD4-4F22-A8A6-1B0F71A75042.jpeg"> | `Photos/5DD2AF7A-0FD4-4F22-A8A6-1B0F71A75042.jpeg` | 800×450 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/5EBA5DF0-3885-4E61-A8F8-3618647E8E31_1_105_c.jpeg" width="140" alt="Photos/5EBA5DF0-3885-4E61-A8F8-3618647E8E31_1_105_c.jpeg"> | `Photos/5EBA5DF0-3885-4E61-A8F8-3618647E8E31_1_105_c.jpeg` | 1182×665 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/60D6AF3C-3E7D-4583-A553-9DBBC6671E97_1_105_c.jpeg" width="140" alt="Photos/60D6AF3C-3E7D-4583-A553-9DBBC6671E97_1_105_c.jpeg"> | `Photos/60D6AF3C-3E7D-4583-A553-9DBBC6671E97_1_105_c.jpeg` | 1024×768 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/64CFE7AF-A3FA-4D1B-B7DB-1ED1EF6A79AE_1_105_c.jpeg" width="140" alt="Photos/64CFE7AF-A3FA-4D1B-B7DB-1ED1EF6A79AE_1_105_c.jpeg"> | `Photos/64CFE7AF-A3FA-4D1B-B7DB-1ED1EF6A79AE_1_105_c.jpeg` | 594×1320 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/6525BE8F-9316-47CA-9BAC-433CD8B76A13_1_105_c.jpeg" width="140" alt="Photos/6525BE8F-9316-47CA-9BAC-433CD8B76A13_1_105_c.jpeg"> | `Photos/6525BE8F-9316-47CA-9BAC-433CD8B76A13_1_105_c.jpeg` | 1182×665 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/6BDFAE61-7A09-4177-B999-A90C67A1000B_1_105_c.jpeg" width="140" alt="Photos/6BDFAE61-7A09-4177-B999-A90C67A1000B_1_105_c.jpeg"> | `Photos/6BDFAE61-7A09-4177-B999-A90C67A1000B_1_105_c.jpeg` | 1024×768 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/74741959-AFCB-4F1D-B510-75F1EDD8C483_1_105_c.jpeg" width="140" alt="Photos/74741959-AFCB-4F1D-B510-75F1EDD8C483_1_105_c.jpeg"> | `Photos/74741959-AFCB-4F1D-B510-75F1EDD8C483_1_105_c.jpeg` | 768×1024 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/76EA6453-CA69-4C4C-867C-F85AA7E05363_1_105_c.jpeg" width="140" alt="Photos/76EA6453-CA69-4C4C-867C-F85AA7E05363_1_105_c.jpeg"> | `Photos/76EA6453-CA69-4C4C-867C-F85AA7E05363_1_105_c.jpeg` | 1182×665 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/79B88CF0-99AE-4772-9102-97E077A813C0.jpeg" width="140" alt="Photos/79B88CF0-99AE-4772-9102-97E077A813C0.jpeg"> | `Photos/79B88CF0-99AE-4772-9102-97E077A813C0.jpeg` | 800×600 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/7BDE847B-DF8A-452F-93AF-F56CBD64AFBA_1_105_c.jpeg" width="140" alt="Photos/7BDE847B-DF8A-452F-93AF-F56CBD64AFBA_1_105_c.jpeg"> | `Photos/7BDE847B-DF8A-452F-93AF-F56CBD64AFBA_1_105_c.jpeg` | 1314×598 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/83DBB647-CCB7-46A4-9C9F-D8C1AD5BF8E3.jpeg" width="140" alt="Photos/83DBB647-CCB7-46A4-9C9F-D8C1AD5BF8E3.jpeg"> | `Photos/83DBB647-CCB7-46A4-9C9F-D8C1AD5BF8E3.jpeg` | 533×400 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/856415F3-4247-4873-AFA2-49D2D2A121E6.jpeg" width="140" alt="Photos/856415F3-4247-4873-AFA2-49D2D2A121E6.jpeg"> | `Photos/856415F3-4247-4873-AFA2-49D2D2A121E6.jpeg` | 750×1000 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/87A48FB9-C71B-48AE-B681-590874689C91_1_105_c.jpeg" width="140" alt="Photos/87A48FB9-C71B-48AE-B681-590874689C91_1_105_c.jpeg"> | `Photos/87A48FB9-C71B-48AE-B681-590874689C91_1_105_c.jpeg` | 768×1024 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/8860B1F8-E10F-4C0A-A811-95B6E521920A_1_105_c.jpeg" width="140" alt="Photos/8860B1F8-E10F-4C0A-A811-95B6E521920A_1_105_c.jpeg"> | `Photos/8860B1F8-E10F-4C0A-A811-95B6E521920A_1_105_c.jpeg` | 768×1024 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/929C89AB-7F90-4D56-9E65-CD72573CD85B.jpeg" width="140" alt="Photos/929C89AB-7F90-4D56-9E65-CD72573CD85B.jpeg"> | `Photos/929C89AB-7F90-4D56-9E65-CD72573CD85B.jpeg` | 828×622 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/946EFBB0-A5CE-4434-BB7D-F04707A90C11_1_105_c.jpeg" width="140" alt="Photos/946EFBB0-A5CE-4434-BB7D-F04707A90C11_1_105_c.jpeg"> | `Photos/946EFBB0-A5CE-4434-BB7D-F04707A90C11_1_105_c.jpeg` | 1024×768 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/97456F97-E9C6-4214-B056-B3A91DD578AA.jpeg" width="140" alt="Photos/97456F97-E9C6-4214-B056-B3A91DD578AA.jpeg"> | `Photos/97456F97-E9C6-4214-B056-B3A91DD578AA.jpeg` | 624×832 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/98E6DA6C-F818-4117-990A-9E222C1B2244_1_105_c.jpeg" width="140" alt="Photos/98E6DA6C-F818-4117-990A-9E222C1B2244_1_105_c.jpeg"> | `Photos/98E6DA6C-F818-4117-990A-9E222C1B2244_1_105_c.jpeg` | 1182×664 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/993BDC0F-58D0-4B15-A418-4350C0974371_1_105_c.jpeg" width="140" alt="Photos/993BDC0F-58D0-4B15-A418-4350C0974371_1_105_c.jpeg"> | `Photos/993BDC0F-58D0-4B15-A418-4350C0974371_1_105_c.jpeg` | 768×1024 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/9D2C6A3E-E4F5-402D-B697-703570D4BBC8_1_105_c.jpeg" width="140" alt="Photos/9D2C6A3E-E4F5-402D-B697-703570D4BBC8_1_105_c.jpeg"> | `Photos/9D2C6A3E-E4F5-402D-B697-703570D4BBC8_1_105_c.jpeg` | 768×1024 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/A566DAD9-4EFD-4C86-9EB9-87806686A120.jpeg" width="140" alt="Photos/A566DAD9-4EFD-4C86-9EB9-87806686A120.jpeg"> | `Photos/A566DAD9-4EFD-4C86-9EB9-87806686A120.jpeg` | 750×1000 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/AA4C4805-CA96-4E6D-A846-85D46F243A7A_1_105_c.jpeg" width="140" alt="Photos/AA4C4805-CA96-4E6D-A846-85D46F243A7A_1_105_c.jpeg"> | `Photos/AA4C4805-CA96-4E6D-A846-85D46F243A7A_1_105_c.jpeg` | 1362×577 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/AB2DA97B-2832-4EE9-8151-A7BD90610D2A_1_105_c.jpeg" width="140" alt="Photos/AB2DA97B-2832-4EE9-8151-A7BD90610D2A_1_105_c.jpeg"> | `Photos/AB2DA97B-2832-4EE9-8151-A7BD90610D2A_1_105_c.jpeg` | 768×1024 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/AB94B7F8-4755-4897-9103-768233667E8A_1_105_c.jpeg" width="140" alt="Photos/AB94B7F8-4755-4897-9103-768233667E8A_1_105_c.jpeg"> | `Photos/AB94B7F8-4755-4897-9103-768233667E8A_1_105_c.jpeg` | 1024×768 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/AFC713AC-7433-40E5-BFAD-ABCD91124070.jpeg" width="140" alt="Photos/AFC713AC-7433-40E5-BFAD-ABCD91124070.jpeg"> | `Photos/AFC713AC-7433-40E5-BFAD-ABCD91124070.jpeg` | 750×1000 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/B011ED52-B40B-4975-8EE2-1643C466E4DC.jpeg" width="140" alt="Photos/B011ED52-B40B-4975-8EE2-1643C466E4DC.jpeg"> | `Photos/B011ED52-B40B-4975-8EE2-1643C466E4DC.jpeg` | 750×1000 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/BBAE6702-B0FD-4787-8A9F-C29EABED92C0_1_105_c.jpeg" width="140" alt="Photos/BBAE6702-B0FD-4787-8A9F-C29EABED92C0_1_105_c.jpeg"> | `Photos/BBAE6702-B0FD-4787-8A9F-C29EABED92C0_1_105_c.jpeg` | 1258×625 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/C1C11DC4-C6B3-42A1-85D2-4C473CC19F06_1_105_c.jpeg" width="140" alt="Photos/C1C11DC4-C6B3-42A1-85D2-4C473CC19F06_1_105_c.jpeg"> | `Photos/C1C11DC4-C6B3-42A1-85D2-4C473CC19F06_1_105_c.jpeg` | 768×1024 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/C46EAD65-7D67-4E02-A6FB-101B5DCDA227_1_105_c.jpeg" width="140" alt="Photos/C46EAD65-7D67-4E02-A6FB-101B5DCDA227_1_105_c.jpeg"> | `Photos/C46EAD65-7D67-4E02-A6FB-101B5DCDA227_1_105_c.jpeg` | 1280×614 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/D0FC2CDB-3F6A-4224-A063-9509F7344697_1_105_c.jpeg" width="140" alt="Photos/D0FC2CDB-3F6A-4224-A063-9509F7344697_1_105_c.jpeg"> | `Photos/D0FC2CDB-3F6A-4224-A063-9509F7344697_1_105_c.jpeg` | 1182×665 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/D4AB6892-4B72-4521-88E7-02187A6D3BDE.jpeg" width="140" alt="Photos/D4AB6892-4B72-4521-88E7-02187A6D3BDE.jpeg"> | `Photos/D4AB6892-4B72-4521-88E7-02187A6D3BDE.jpeg` | 750×1000 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/D4BE92E0-1E2C-4CB6-8462-D455B2CECCAC_1_105_c.jpeg" width="140" alt="Photos/D4BE92E0-1E2C-4CB6-8462-D455B2CECCAC_1_105_c.jpeg"> | `Photos/D4BE92E0-1E2C-4CB6-8462-D455B2CECCAC_1_105_c.jpeg` | 1024×768 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/D6C8A02A-0B64-4FBF-BDA0-ACC782F9E281_1_105_c.jpeg" width="140" alt="Photos/D6C8A02A-0B64-4FBF-BDA0-ACC782F9E281_1_105_c.jpeg"> | `Photos/D6C8A02A-0B64-4FBF-BDA0-ACC782F9E281_1_105_c.jpeg` | 768×1024 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/DA849B23-CC85-440F-A07B-610EA3EE3D7F_1_105_c.jpeg" width="140" alt="Photos/DA849B23-CC85-440F-A07B-610EA3EE3D7F_1_105_c.jpeg"> | `Photos/DA849B23-CC85-440F-A07B-610EA3EE3D7F_1_105_c.jpeg` | 1024×768 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/DD60BEA0-696E-472F-BD09-41A50B0C7114.jpeg" width="140" alt="Photos/DD60BEA0-696E-472F-BD09-41A50B0C7114.jpeg"> | `Photos/DD60BEA0-696E-472F-BD09-41A50B0C7114.jpeg` | 853×640 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/DDAA4417-EEFC-40B2-9B33-674DE3D6D55D.jpeg" width="140" alt="Photos/DDAA4417-EEFC-40B2-9B33-674DE3D6D55D.jpeg"> | `Photos/DDAA4417-EEFC-40B2-9B33-674DE3D6D55D.jpeg` | 736×414 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/E30C9A80-523F-49B6-BF69-BA0D31F4CAF1.jpeg" width="140" alt="Photos/E30C9A80-523F-49B6-BF69-BA0D31F4CAF1.jpeg"> | `Photos/E30C9A80-523F-49B6-BF69-BA0D31F4CAF1.jpeg` | 828×622 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/E42A1375-2AB6-4C74-9964-52FDBE388EB8_1_105_c.jpeg" width="140" alt="Photos/E42A1375-2AB6-4C74-9964-52FDBE388EB8_1_105_c.jpeg"> | `Photos/E42A1375-2AB6-4C74-9964-52FDBE388EB8_1_105_c.jpeg` | 665×1182 | `photo` | 实拍照片水印载体样本 |
| <img src="Photos/E9738140-5FE8-46BF-98B3-A41E266E5E43.png" width="140" alt="Photos/E9738140-5FE8-46BF-98B3-A41E266E5E43.png"> | `Photos/E9738140-5FE8-46BF-98B3-A41E266E5E43.png` | 711×400 | `photo` | 实拍照片水印载体样本 |

## 3、二维码截图（5 张）

| 图片 | 文件 | 尺寸 | 分类 | 说明 |
| --- | --- | --- | --- | --- |
| <img src="QR/13703B00-0433-4578-8A54-9B8A8BCA3A86_1_105_c.jpeg" width="140" alt="QR/13703B00-0433-4578-8A54-9B8A8BCA3A86_1_105_c.jpeg"> | `QR/13703B00-0433-4578-8A54-9B8A8BCA3A86_1_105_c.jpeg` | 886×886 | `qr_screenshot` | 二维码截图，水印载体样本 |
| <img src="QR/733AB64B-9D32-40EC-8BD5-E473FE3A4780_4_5005_c.jpeg" width="140" alt="QR/733AB64B-9D32-40EC-8BD5-E473FE3A4780_4_5005_c.jpeg"> | `QR/733AB64B-9D32-40EC-8BD5-E473FE3A4780_4_5005_c.jpeg` | 180×180 | `qr_screenshot` | 二维码截图，小尺寸边界样本 |
| <img src="QR/A3ED3341-1351-4766-A51B-948796BF33D9_1_105_c.jpeg" width="140" alt="QR/A3ED3341-1351-4766-A51B-948796BF33D9_1_105_c.jpeg"> | `QR/A3ED3341-1351-4766-A51B-948796BF33D9_1_105_c.jpeg` | 886×886 | `qr_screenshot` | 二维码截图，水印载体样本 |
| <img src="QR/B37359D5-574D-4C59-BFA5-D2621EFC4E4D_4_5005_c.jpeg" width="140" alt="QR/B37359D5-574D-4C59-BFA5-D2621EFC4E4D_4_5005_c.jpeg"> | `QR/B37359D5-574D-4C59-BFA5-D2621EFC4E4D_4_5005_c.jpeg` | 180×180 | `qr_screenshot` | 二维码截图，小尺寸边界样本 |
| <img src="QR/E19C1166-C180-4F49-AA8E-ED504D0F4035_4_5005_c.jpeg" width="140" alt="QR/E19C1166-C180-4F49-AA8E-ED504D0F4035_4_5005_c.jpeg"> | `QR/E19C1166-C180-4F49-AA8E-ED504D0F4035_4_5005_c.jpeg` | 92×83 | `qr_screenshot` | 二维码截图，极小尺寸（容量不足时跳过） |
