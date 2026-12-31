# Content rating + target audience

Play Console → App content → Content ratings (IARC questionnaire) and
Target audience and content. The rating is assigned by the
questionnaire; the expected outcome for these answers is **Everyone**
(and the regional equivalents, e.g. PEGI 3), but do not promise a
rating in the listing — answer truthfully and take what IARC assigns.

## Questionnaire answers

- **Category:** Utility / Productivity / Finance (choose the closest
  the form offers; not a game)
- Violence, blood, sexual content/nudity, profanity, crude humour:
  **No** to all
- Drugs, alcohol, tobacco references: **No**
- Gambling, simulated gambling, real-money gambling: **No**
  (budgeting is not gambling; no prizes, no wagering)
- Horror/fear content: **No**
- **User-generated content / user interaction:** Household members
  share budget data only with their own invited household. No public
  posting, no chat, no profiles visible to strangers, no content
  shared with other users outside the household. Answer the form's
  interaction questions on that basis; if a question asks whether
  users can communicate/exchange content, the accurate answer is
  **only within their private household** — pick the closest option
  and use any free-text field to say so.
- **Shares user location:** No
- **Digital purchases:** No (free, no in-app purchases)
- **Unrestricted internet access / web browsing:** No — the app talks
  to its own backend and Plaid; it is not a browser. (Merchant logos
  fetched by the app do not make it unrestricted browsing.)
- **Personal information shared with third parties:** No (see
  `DATA_SAFETY.md`)

## Target audience and content

- **Target age groups:** **18 and over** only. STAGE is a household
  finance app for adults; it is not designed for or directed at
  children.
- **Appeals to children:** No. Do not opt into Designed for Families.
- Because the target audience excludes children, the Families policy
  requirements (approved ads SDKs, etc.) do not apply — there are no
  ads or analytics SDKs in any case.
- **News app:** No · **Government app:** No · **Health app:** No ·
  **Financial features declaration:** complete it — STAGE is a
  budgeting/tracking tool. It does **not** provide banking, payments,
  lending, credit, investing, crypto, or financial advice, and does
  not move money. Declare exactly that; if the form lists "personal
  finance management / budgeting", select it and nothing else.
