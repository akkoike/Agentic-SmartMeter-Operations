# Standards and Compliance Survey for APAC Smart Meter Data Analytics and Human Decision-Support AI

**Survey reference date: October 26, 2026**  
**Focus countries: Japan, Singapore, India, Australia, and South Korea**  
**Survey type: Comparative survey of regulations and concepts + technical organization for implementation**

## Executive Summary

When prioritizing international standards, it is appropriate to refer separately to **IEC 62056 / DLMS, COSEM, OBIS** for meter data exchange and to **IEC 61968-9 / CIM** for integration between business systems such as HES/MDMS; they must not be treated as a single "APAC-wide HES API/JSON specification".[^std-obis][^std-cosem][^std-app][^std-cim]
Separately from these interoperability standards, each country's personal data protection, eligibility for third-party data access, cross-border transfer, critical infrastructure, metrology and billing, and individual procurement contracts must be checked.[^jp-appi][^sg-pdpa][^in-cert][^au-cdr][^kr-pipa]
The key country-specific differences are Japan's B-route and accredited association scheme; Australia's CDR eligibility, consent, and dedicated data protection; India's procurement conditions including in-country hosting and the phased commencement of the DPDP Act; and South Korea's legal obligations on high-impact AI.[^jp-broute][^jp-smdsa][^au-representative][^in-sbd][^in-commencement][^kr-ai]
The baseline product design proposal is **read-only acquisition from OT, separation of raw data and estimates, evidence-backed proposals, substantive human approval, and execution through existing business procedures**. However, human approval does not exempt the service from data protection or AI-related obligations.[^std-62443][^std-42001][^kr-adm][^au-adm]

## 1. Survey Assumptions and How to Read This Report

- The scope is a service that analyzes individual customers' electricity consumption and prompts humans to make decisions on anomaly detection, bill checking, energy saving, demand forecasting, and the like. As a **design assumption**, bill finalization, correction of metered values, remote disconnection, and load control are out of the initial scope.
- This report distinguishes **[Law] / [Market or institutional rule] / [Standard] / [Contract] / [Voluntary guideline] / [Design proposal] / [Unverified]**. It does not infer an obligation to adopt, or a right of access, in any country solely from the existence of an international standard.
- As a working classification, HES refers to meter collection and management, MDMS to validation, management, and business integration of metering data, and OT to the operational technology domain of power equipment. Boundaries differ by product and operator, so the diagram below is a **design proposal**, not a normative standard configuration.[^std-cim][^std-62443]
- There are limits to verifying that laws and standards are current. Items whose primary text could not be checked are not stated definitively and are left as items to verify before contracting and production rollout. The survey of standards relies mainly on the publishers' public summaries and does not verify every clause of the paid full texts.

## 2. Comparison of the Five Countries: What Can Be Shared and What Requires Local Handling

| Country | Main data acquisition paths and formats confirmed | Main compliance issues | Priority gates for product rollout |
|---|---|---|---|
| Japan | ECHONET Lite on the in-home B-route. As a separate path, consented individual data provision through the accredited association. The association's materials describe 30-minute power data. | Purpose, third-party provision, supervision of contractors, and provision to foreign parties under the APPI. The information-provision scheme under the Electricity Business Act. | First choose between connection via in-home devices and a provision scheme such as the accredited association, then finalize consent, linking to supply points, and connection conditions.[^jp-broute][^jp-scheme][^jp-smdsa][^jp-appi] |
| Singapore | 30-minute values viewable in the SP app. EMA's Metering Code exists. A generally available API right for third-party analytics providers is unverified. | PDPA, cross-border transfer, and the Cybersecurity Act for covered entities. | Separate the customer's right to view from your own right to machine acquisition. Confirm connection contracts and processing conditions with SP, retailers, and metering service providers.[^sg-meter][^sg-code][^sg-pdpa][^sg-cyber] |
| India | REC's AMISP Standard Bidding Document refers to IS 15959 Part 2/3 and describes 15-/30-minute blocks. | CERT-In 6-hour reporting and 180-day in-country logs. In-country hosting etc. when adopted in procurement. Phased commencement of the DPDP Act. | Separate the specifications adopted by each DISCOM, HES integration, cloud eligibility and location, and current obligations versus scheduled commencement.[^in-sbd][^in-cert][^in-commencement][^in-rules] |
| Australia | MDFF NEM12/NEM13 and the consent-based CDR Energy API are separate mechanisms. | CDR eligibility, Privacy Safeguards, and derived data. SOCI for covered assets. Scheduled commencement of automated decision-making transparency. | Finalize the CDR participation model (accreditation, representative, etc.), the scope of consent, and the treatment of derived analytics. Do not confuse this with market participant connections.[^au-mdff][^au-api][^au-representative][^au-derived][^au-adm] |
| South Korea | The verified PowerPlanner manual shows 15 minutes for high voltage and 60 minutes for low voltage. Statistics publication and consent-based individual data services are separate. | Outsourcing, cross-border transfer, and automated decisions under the PIPA. Whether AI in the energy supply domain qualifies as high-impact. | Check KEPCO's eligible customers, consent, and API contract separately from the applicability assessment under the AI Basic Act.[^kr-planner][^kr-eds][^kr-pipa][^kr-ai] |

**Note on the comparison:** Measurement interval, on-device retention, granularity of external provision, acquisition latency, billing calculation unit, and market settlement interval are different concepts. For example, Australian MDFF handles 5/15/30 minutes, and the Korean manual above describes provision granularity by customer category. You cannot assume that "normalizing all of APAC to 15-minute values loses no raw data."[^au-mdff][^kr-planner]

## 3. International Standards to Prioritize

### 3.1 Data Exchange and Semantic Models

| Priority | Standard | Scope and use | What must not be misunderstood |
|---|---|---|---|
| Top priority | IEC 62056-6-1: OBIS | Identification system for metering items. The basis for mapping country- and vendor-specific fields to their meanings. | OBIS is neither a permission for third-party access nor a cloud API specification.[^std-obis] |
| Top priority | IEC 62056-6-2: COSEM interface classes | Object model for handling the meter through its communication interface. | Check the adopted classes, profiles, and permissions for each implementation.[^std-cosem] |
| Top priority | IEC 62056-5-3: DLMS/COSEM application layer | Services and protocol of the application layer. | Keep the COSEM semantic model, the application layer, and the transport method separate.[^std-app] |
| Top priority | IEC 61968-9: CIM-based meter reading/control integration | Information model for interfaces between enterprise systems such as HES, MDMS, and customer/billing systems. | The public summary excludes communication protocol details. It is not fixed to REST/JSON.[^std-cim] |
| Priority in Japan | ISO/IEC 14543-4-3, IEC 62394 / ECHONET Lite | The former relates to communication middleware, and the latter to international standardization of device object requirements. Important for B-route products. | Do not treat ECHONET Lite and wide-area HES connection as the same layer.[^std-echonet][^jp-broute] |
| Depends on use | IEC 62325, IEC 61850 | The former is the framework for market communication, and the latter for power utility automation. Consider them when extending the scope to market integration, distribution/DER, etc. | Do not require full implementation of both merely because of meter consumption data analytics.[^std-market][^std-61850] |
| Metrology use | IEC 62052/62053, OIML R 46 | Frameworks used for meter requirements and accuracy and for legal metrology. | AI estimates do not have the same legal effect as metered values from verified meters. OIML recommendations and national approval are separate.[^std-oiml][^jp-broute] |

**Recommended approach:** Use a two-tier configuration in which the meter side accepts local profiles such as DLMS/COSEM and the business integration side aligns with the CIM semantic model. Make Australian MDFF, CDR, Japanese B-route, etc. separate adapters, and store the original items, versions, units, and quality codes. This is a **design proposal** of this survey, not a statutory specification common to the five countries.[^std-cim][^au-mdff][^au-api][^jp-broute]

### 3.2 Security, Privacy, and AI Management

| Standard/framework | What it assesses | Caveats when describing conformance/certification |
|---|---|---|
| IEC 62443 | Role-based controls for OT/IACS. 3-3 covers system requirements and security levels, 4-1 secure development, and 4-2 component requirements. | Distinguish the assessment targets: organization, development process, product, and system. Do not label it collectively as "the whole service is 62443 certified".[^std-62443][^std-62443-41][^std-62443-42][^std-62443-33] |
| IEC 62351 | Family of security standards for power system communications. | It complements 62443 rather than replacing it. This survey did not check the latest editions of the individual parts.[^std-62351] |
| ISO/IEC 27001 | ISMS requirements for an organization. | Check whether the certification scope includes this service, its operating sites, and outsourced processing.[^std-27001] |
| ISO/IEC 27019:2024 | Controls for the energy industry based on 27002. AMI is also in scope. | **Do not call it an independent ISMS requirements standard of the same kind as 27001.** Incorporate its controls into the ISMS.[^std-27019] |
| ISO/IEC 27701:2025 | Management system requirements for a PIMS. ISO's official description treats it as a standalone MSS. | Do not apply the 2019 edition's description as an extension to 27001/27002 to the 2025 edition as is. Check the certification transition conditions separately.[^std-27701] |
| ISO/IEC 42001:2023 | Requirements for an AI management system. | Do not equate certification of organizational management with assurance of model accuracy or safety.[^std-42001] |
| ISO/IEC 23894:2023 | Guidance on AI risk management. | It is not a requirements standard like 42001.[^std-23894] |
| NIST AI RMF | Voluntary AI risk management framework. | It is neither an international treaty nor a certification scheme, and it does not substitute for national laws.[^std-nist] |

**[Design proposal]** First establish information management equivalent to 27001 and the power-sector controls of 27019, and map the OT connection points to the roles and targets of 62443. We recommend using 42001/23894 for the responsibility boundaries, evaluation, and change management of AI operations, and keeping a separate mapping table for each country's laws.[^std-27001][^std-27019][^std-62443][^std-42001][^std-23894]

## 4. Country Details

### 4.1 Japan

**Data paths and formats [Standard / Scheme]**

The confirmed Low-Voltage B-Route Operation Guidelines version 5.0 describe data provision to in-home EMS and similar systems using ECHONET Lite, and information acquisition via the A-route. For B-route device connection, authentication, and acquisition timing, these guidelines and the conditions of the relevant transmission and distribution operator must be checked. In this survey, the complete source URL of version 5.1, said to be the 2026 edition, could not be re-verified, so it is not adopted as the latest edition.[^jp-broute]

Cumulative energy at fixed times and instantaneous power are different items. **Do not treat cumulative values as the consumption of the interval as is**; the design must handle difference calculation, resets and overflow, missing data, and units and multipliers. Descriptions relating to billing transactions and certification must not be extended to instantaneous values or to AI-corrected values in general.[^jp-broute]

As a scheme for third-party use of information held by general transmission and distribution operators, we confirmed the accredited association scheme related to Articles 37-3 to 37-5 of the Electricity Business Act. The Electric Power Data Management Association's 2025 materials describe consent and API integration for individual data, membership-based provision, 30-minute data, and 3-year retention in the data lake. **These 3 years are the operating period described by the association, not a law that uniformly requires 3-year retention of personal data for all services.**[^jp-scheme][^jp-smdsa]

No definition of "C-route" in primary government sources could be confirmed, so this report does not adopt a classification based on that term. Specify the data provider, recipient, consent, and contract. Nor does this report conclude that all acquisition other than through the accredited association is illegal. The association's own materials include exceptions such as use by local governments for disaster recovery, so the legal basis must be checked for each intended path.[^jp-smdsa]

**Personal information protection [Law]**

Consider applying the APPI to usage history linked to individuals. In addition to purpose, necessity, security control, and third-party provision, organize the requirements as **supervision of contractors under Article 25 and provision to third parties in foreign countries under Article 28**. Do not handle domestic outsourcing and foreign provision with the same exception alone; check the usage rights of cloud/LLM providers, access from abroad, sub-contracting, and use for training.[^jp-appi][^jp-offshore]

**Power and AI governance [Industry guideline / Law / Voluntary guideline]**

METI's 2025 supply chain security guide is a document for assessing procurement and outsourcing relationships for power control systems. The AI Guidelines for Business are positioned as non-binding soft law. On the other hand, the Act on Promotion of Research and Development and Utilization of AI-Related Technologies also exists, so this report does not conclude that "Japan has no law on AI."[^jp-ot][^jp-ai-guide][^jp-ai-act]

**Rollout gate [Design proposal]**: Decide between B-route device integration and data provision through the scheme, and confirm the connection specifications, consent evidence, and identity linking of supply points. Separate writes to the billing master from AI proposals, and reflect the retention and re-provision conditions of the association and business partners in your own retention policy.[^jp-broute][^jp-smdsa][^jp-appi]

### 4.2 Singapore

**Data paths and formats [Market rule / Operator service]**

EMA's consumer information describes 30-minute interval consumption from advanced meters and viewing in the SP app. From amendment-related documents issued by EMA, we also confirmed that the **Metering Code** covers the minimum conditions for metering service providers and the specifications of metering equipment. However, all amendments to the full current code and third-party API contracts have not been confirmed.[^sg-meter][^sg-code]

A consumer being able to view data in the app is different from an analytics vendor being able to obtain data from SP via an API. A national DLMS/COSEM mandate, a publicly available third-party API, and a national common HES JSON could not be confirmed in this survey. Do not make these assumptions in proposals; confirm permissions and formats with SP, retailers, and metering service providers.[^sg-meter][^sg-code]

**Personal information protection [Law]**

For the PDPA, confirm the purposes of collection, use, and disclosure and their basis such as consent, protection, retention limitation, and the responsibility split for outsourced processing. The cross-border transfer provision is **Section 26**. It is a mechanism to ensure a comparable standard of protection, and this report does not conclude on that basis that "domestic storage of all data is mandatory." However, the application of specific transfer mechanisms, contracts, and exceptions needs to be checked against the original text.[^sg-pdpa][^sg-transfer]

For notification to the PDPC, we confirmed guidance that it must be made as soon as practicable, and no later than **3 calendar days**, after assessing that a breach is notifiable. **Do not express this as equivalent to 72 hours.** Also keep the conditions for notifying individuals and notifying the authority separate. The specific application of the significant harm and scale thresholds still lacked verification against the original text even in this additional verification, and remains an item to check before go-live.[^sg-breach]

**OT and AI [Law / Voluntary framework]**

The Cybersecurity Act applies after confirming the covered entities, such as designated CII. For the 2024 amendment, we confirmed that the provisions listed in Gazette S 677/2025 **commenced on October 31, 2025**. This report does not treat all provisions of the amendment as having commenced on the same date. Even when using cloud and supply chains, distinguish the customer's responsibilities and contractual obligations from the vendor's own designation and applicability.[^sg-cyber][^sg-commencement]

AI Verify is a voluntary testing and process framework; using it does not mean that the conditions under the PDPA or for the power business have been met.[^sg-ai]

**Rollout gate [Design proposal]**: In the first engagement, secure a data provision contract and the actual schema, and agree on the PDPA role, purposes, and offshore processing. We recommend a configuration that does not make the existence of a public third-party API a premise of the business plan.[^sg-pdpa][^sg-code]

### 4.3 India

**Data formats and procurement [Standard reference / Contract]**

In REC's AMISP Standard Bidding Document v4, we confirmed that the HES accepts data conforming to **IS 15959 Part 2/Part 3** and that consumption etc. are handled in **15-/30-minute blocks**. This is a model procurement specification and is not equated with a statute that imposes a uniform granularity on all meters nationwide.[^in-sbd]

The same bidding document states "All Services including data should be hosted in India", the use of MeghRaj/MeitY empanelled cloud, and the location of related physical servers etc. in data centers in India. This becomes a strong design constraint in engagements that adopt it, but it is important **not to describe it as a uniform localization requirement under the DPDP Act**.[^in-sbd]

The exact scope of each Part of IS 16444, the correspondence of all Parts of IS 15959, and the full text of the latest amendments to the CEA metering regulations are unverified. The description "IS 16444 Part 2 = communication specification" is not adopted. Nor does this report infer from meter-side standard references that a common REST API exists between HES and MDMS.[^in-sbd]

**Cybersecurity [Directions under law]**

CERT-In's 2022 Directions require the listed service providers, intermediaries, data centres, body corporate, and government organizations to report specified incidents **within 6 hours of noticing them or being notified of them**, and to retain the logs of all ICT systems **for a rolling 180 days within Indian jurisdiction**. In-country storage of all consumption data and in-country retention of logs are different matters. Whether copies abroad are permitted is not settled by that original text alone.[^in-cert]

The CEA's cybersecurity guidelines for the power sector also need a scope check, but in this survey we could not settle the detailed obligation mapping for the 2021 text and the latest amendments. We avoid citing CERT-In's 6-hour requirement as if it were a clause of the CEA document itself.[^in-cea]

**DPDP [Enacted law / Phased commencement]**

The obtained commencement notification and the DPDP Rules 2025 provide for phased commencement counted from the Gazette publication date of November 13, 2025. **It is incorrect to treat all the main substantive data processing obligations as in force as of October 26, 2026.**[^in-commencement][^in-rules]

| Category | Commencement description confirmed | As of the survey reference date |
|---|---|---|
| Initial commencement | Provisions related to the Board etc., Rules 1, 2, and 17–21, etc. | In force |
| After 1 year | Section 6(9) of the Act etc., Rule 4 relating to Consent Managers | Not yet reached |
| After 18 months | Main notice, consent, and processing obligations etc., Rules 3, 5–16, 22, and 23, etc. | Not yet reached |

Because the PIB explainer also mentions a date of the 14th, the table above prioritizes the Gazette text's wording, **"1 year / 18 months from the date of publication"**. In implementation, distinguish Section 8 of the Act = general obligations, Section 9 = children etc., and Section 10 = Significant Data Fiduciary, and set the start of application accordingly.[^in-commencement][^in-rules][^in-act]

The transitional relationship with the existing IT Act and the SPDI Rules also needs to be checked separately. This report does not automatically treat electricity consumption as falling under the sensitive information listed in the existing SPDI Rules merely because it is linked to an individual. Direct verification of the original 2011 Rules on this point is lacking.

**Rollout gate [Design proposal]**: Give top priority to the bid clauses adopted by each DISCOM, and finalize the in-country cloud, logs, audit, and HES connection. Build the DPDP commencement schedule into contracts and the feature plan. This survey supports neither "automatic disconnection is permitted if AI decides" nor "human approval is always legally required."

### 4.4 Australia

**MDFF and CDR are separate [Market specification / Data sharing scheme]**

We checked the text of AEMO's **MDFF Specification NEM12 & NEM13 v2.7, effective December 1, 2025**. NEM12 is the exchange format for interval metering and NEM13 for accumulation metering. The specification states explicitly that MDFF has effect within the purposes of the NER and that, in case of inconsistency, the NER/National Electricity Law prevails.[^au-mdff]

| NEM12 record | Main contents |
|---|---|
| 100 | File header, version, creation time, sending and receiving participants |
| 200 | NMI, register and meter identification, unit, IntervalLength, etc. |
| 300 | Date, columns of interval values, quality and reason, update time, etc. |
| 400 | Quality and event information that differs for each range of intervals |
| 500 | Relevant B2B/meter-reading-related information |
| 900 | End of file |

IntervalLength in record 200 is **5/15/30 minutes**, and the number of values in record 300 is 1440 ÷ IntervalLength according to the specification. NEM13 record 250 contains the previous and current register values, times, quality, calculated Quantity, etc. Retain quality codes, units, and direction during normalization. Do not carry general daylight saving time handling into MDFF's time rules unconditionally; check the time basis of the original specification.[^au-mdff]

CDR Energy is a separate API. The official specification repository we checked contains `GET /energy/electricity/servicepoints/{servicePointId}/usage` for individual usage and `GET`/`POST /energy/electricity/servicepoints/usage` for bulk retrieval. Because POST is also used for search and retrieval, do not judge something to be a control function from the HTTP verb alone. The cited API table has no remote disconnection or billing change permissions, but this report does not assert that such functions will never exist anywhere in the CDR scheme in the future.[^au-api]

**Regional differences [Limits of verification]**: The NEM and all of Australia do not have the same scope. Rollout to WA/NT etc. assumes that the schemes are checked separately. In this survey, we could not directly retrieve the text of the primary page listing the NEM regions, so a comprehensive state-by-state law applicability table is not presented.[^au-nem]

**CDR and privacy [Law / Scheme]**

Consumer consent alone does not meet the CDR participation requirements. Accreditation or a prescribed structure such as a representative arrangement is required; we confirmed that under the representative model, a non-accredited business enters into a written contract with an unrestricted accredited person.[^au-cdr][^au-representative]

The CDR Privacy Safeguards are **8 = overseas disclosure, 11 = quality, 12 = security and destruction or de-identification of redundant data**. In addition, data derived wholly or partly from CDR data is also included in CDR data, so a design premised on "once converted to AI output, only the ordinary APPs apply" is dangerous.[^au-safeguards][^au-derived]

**Critical infrastructure and AI [Law / Scheduled commencement]**

Under SOCI, confirm the responsible entity of the relevant asset. Cloud and data processing providers themselves may also be covered as a critical data storage or processing asset if they meet prescribed conditions, such as processing business critical data of critical infrastructure customers. It cannot be said uniformly that "it does not apply directly to cloud vendors."[^au-soci-cloud]

For covered incidents, the guidance states that reports are due within **12 hours** of becoming aware for a significant impact and within **72 hours** for a relevant impact. Design an assessment and contact path separate from personal data breach handling.[^au-soci-report]

The OAIC advises that from **December 10, 2026**, privacy policies must disclose cases where a computer program makes decisions that significantly affect individuals' rights or interests, or is used in making such decisions. This is not yet in force as of the reference date, but it is important that **decision support for humans may also be covered**. We have not comprehensively verified whether a comprehensive AI law exists or all developments in proposals.[^au-adm]

**Rollout gate [Design proposal]**: First finalize the CDR participation model, consent, and data processing; if handling MDFF, check the separate market and operator contracts. Build in provenance management of CDR data, including AI inferences, and the transparency measures scheduled to commence.[^au-representative][^au-derived][^au-adm]

### 4.5 South Korea

**Data paths and granularity [Operator service]**

KEPCO's 2024 PowerPlanner manual describes the provision of usage, charges, consumption patterns, etc. to AMI customers, and lists time-of-day usage as **15 minutes and 96 records/day for high voltage, and 60 minutes and 24 records/day for low voltage**. This is the provision granularity in that service document, not proof that the internal measurement of all meters in South Korea uniformly uses that interval.[^kr-planner]

The registration manual describes customer number/meter number and mobile phone authentication. There are also ineligible cases, such as households under bulk billing, so this report does not assume that simply being a resident at the same address enables use.[^kr-registration]

EN:TER separately presents a public portal handling statistics by region etc. and EDS-Market, which lets individuals view and provide their own power data. For business API use, connection eligibility, consent, terms and conditions, and provided items must be checked; this report does not describe it as a nationwide, unconditional open API. Mandatory application of KS C IEC 62056 to all KEPCO meter models and a public JSON schema are unverified.[^kr-eds][^kr-statistics]

**PIPA [Law]**

Check Article 26 on outsourcing, Article 28-8 on cross-border transfer, and Article 37-2 on automated decisions. Cross-border transfer is not limited to separate consent; there are multiple statutory bases, such as notice of outsourcing/storage necessary for complying with laws or performing contracts, so determine the applicable basis for each intended processing.[^kr-pipa]

Article 37-2 provides a right to refuse etc. when a decision made by fully automated processing of personal information significantly affects rights or obligations. There are exceptions to the right to refuse when the basis is consent, law, or contract, but **it cannot be read as uniformly removing the right to request an explanation as well.** Operations that distinguish substantive human review from a mere approval button are important.[^kr-adm][^kr-legal-basis]

In case of a breach, distinguish notification of individuals under Article 39 of the Enforcement Decree from reporting to the authority under Article 40. Under the framework of 72 hours in principle, check the conditions for reporting to the authority, such as 1,000 or more affected people, sensitive or unique identification information, and unauthorized external access. Also check the treatment of exceptions and emergency measures in the original text.[^kr-breach-person][^kr-breach-regulator]

**AI Basic Act [Law]**

We checked the text of the AI Basic Act, which **takes effect on January 22, 2026**. Article 2(4) includes energy supply among the target domains of high-impact AI, but the definition also requires a significant impact on, or risk to, life, physical safety, or fundamental rights. **Not all power-related AI is automatically high-impact.**[^kr-ai]

If the AI qualifies as high-impact, consider prior notice under Article 31, review and confirmation of applicability under Article 33, and risk management, explanation, user protection, human oversight, and documentation under Article 34. The impact assessment under Article 35 is a best-effort obligation, so not all provisions are treated as obligations of equal strength. The Enforcement Decree also contains details, and commencement of the Act versus individual grace periods and transitional measures must be checked separately.[^kr-ai][^kr-ai-decree]

**OT [Law / Conditions of application]**: The Act on the Protection of Information and Communications Infrastructure centers on the individual designation of major facilities, so this report does not assume that all facility management obligations apply directly to your AI service merely because it belongs to the energy sector. Final confirmation of whether ISMS and ISMS-P certification are mandatory or voluntary is also lacking in this survey.[^kr-ciip]

**Rollout gate [Design proposal]**: First finalize KEPCO's eligible customers, contract, consent, and granularity. In parallel, assess high-impact AI applicability and PIPA automated-decision applicability separately, and implement notice, explanation, and human oversight where applicable.[^kr-planner][^kr-eds][^kr-adm][^kr-ai]

## 5. Cross-Cutting Constraints: Offshore Processing, Retention, and Incidents

### 5.1 Data Location and Retention

| Country | Position confirmed | Incorrect generalization |
|---|---|---|
| Japan | Provision to foreign parties and supervision of contractors under the APPI. 3-year data lake retention in the Electric Power Data Management Association's materials. | It is not the case that "all power data in Japan must be stored domestically and retained for 3 years."[^jp-offshore][^jp-smdsa] |
| Singapore | Conditions for cross-border transfer under Section 26 of the PDPA. | "The PDPA prohibits all offshore processing" is inaccurate.[^sg-pdpa][^sg-transfer] |
| India | Separate CERT-In's 180-day in-country logs from in-country hosting of all services and data when AMISP is adopted. | Do not describe contractual requirements as general obligations under the DPDP Act.[^in-cert][^in-sbd] |
| Australia | CDR PS8 and PS12 confirmed. SOCI is also considered for covered assets. | Do not assert that "no CDR data can be transferred overseas" or that "cloud is outside SOCI."[^au-safeguards][^au-soci-cloud] |
| South Korea | Transfer bases under Article 28-8 of the PIPA confirmed. | Do not conclude that "domestic storage of all smart meter data is uniformly mandatory."[^kr-pipa] |

**[Design proposal]** Define the retention purpose and basis separately for consumption data, personal identification mapping tables, consent, billing evidence, audit logs, and model evaluation materials. Rather than uniformly applying the longest period in any country to all data, adopt a policy that balances statutory and contractual retention with deletion and minimization.

### 5.2 Do Not Run Reporting Deadlines on the Same Clock

| Scheme | Deadline and conditions confirmed in this survey | Implementation caveats |
|---|---|---|
| Japan APPI | The scheme for reporting breaches etc. and notifying individuals was confirmed. Final verification of detailed deadlines and applicable conditions against the original text is incomplete. | Do not reuse other countries' 72 hours.[^jp-appi] |
| SG PDPA | As soon as practicable after assessing that a breach is notifiable, and no later than 3 calendar days. | Do not express it as 72 hours in hour units.[^sg-breach] |
| India CERT-In | 6 hours from noticing or being notified of a specified incident. | Keep the legal sources for security incidents and personal data breaches separate.[^in-cert] |
| Australia SOCI | After becoming aware of a covered incident, 12 hours for a significant impact / 72 hours for a relevant impact. | Confirm the covered asset and impact classification. Separate from the personal information scheme.[^au-soci-report] |
| South Korea PIPA | Notification of individuals, and conditional reporting to the authority within 72 hours in principle. | Determine the conditions based not only on the number of people but also on the data type and intrusion path.[^kr-breach-person][^kr-breach-regulator] |

**[Design proposal]** In incident management, store "detection time", "awareness time", "time assessed as notifiable", "impact classification", "deadline per scheme", and "transmission evidence" as separate fields. Do not make AI detection the sole legal determination; provide a path for quick escalation to the person in charge.

## 6. Recommended Architecture and Data Model

The following is an **original design proposal** based on the survey results, not a formally mandated configuration or official JSON of any international standard. It draws on the layer separation between metering exchange and enterprise integration, OT controls, and AI risk management.[^std-cim][^std-62443][^std-42001][^std-23894]

```mermaid
flowchart LR
  subgraph OT["Utility and field OT"]
    M["Smart meter"] --> H["HES / MDMS"]
  end
  H --> G["Authorized read-only integration and replication"]
  B["B-route / CDR / consent-based provision service"] --> G
  G --> R["Storage of raw data, versions, quality, and acquisition permissions"]
  R --> V["Validation, unit/time normalization, retention of VEE information"]
  V --> A["Analytics / forecasting / evidence-backed AI proposals"]
  A --> Q["Human review, approval/rejection, and recording of reasons"]
  Q --> W["Existing business procedures with authority"]
  C["Consent, contract, purpose of use, and regional policy"] -.-> G
  C -.-> A
  R -.-> E["Evidence for audit, explanation, and reproduction"]
  Q -.-> E
```

**Proposed control boundary:** Do not give the AI credentials for controlling the HES or meters, and do not give it permission to update the billing master. Execution after approval is also performed by business systems that hold the existing permissions, contracts, and notification procedures. Whether to adopt a unidirectional gateway or similar depends on the risk assessment, and it is not described as a statutory requirement for every engagement.

### 6.1 Items That Must Not Be Dropped During Normalization

| Item group | Example items to retain in the original model | Reason |
|---|---|---|
| Source and version | Provider, acquisition path, original record ID, schema/standard version, acquisition time | Even within the same country, specifications and permissions differ by provision path. |
| Meaning of the measurement | Instantaneous/cumulative/interval quantity, original item, OBIS etc., direction, unit, accuracy | Do not confuse cumulative values with interval consumption, or import with export. |
| Time | Interval start and end, original timestamp, original time basis, time zone/offset | Distinguish market time from local calendar time. Do not decide whether daylight saving time applies from the country name alone. |
| Conversion | CT/VT ratio, meter multiplier, primary/secondary value, already-applied flag | Prevent double application of multipliers. |
| Quality | Measured/estimated/corrected/missing, original quality code, VEE, revision number | Do not treat estimates as measurements, and do not overwrite raw data. |
| Usage permissions | Consent or other legal basis, purpose, provision contract, validity period, processing region | A single "customer consent obtained" bit is not enough. |
| AI and humans | Model version, input provenance, basis for the proposal, uncertainty, approver, reason for the decision | Prepares for explanation, reproduction, and handling of objections. |

This table is a design checklist, not a reproduction of an official schema. The underlying concepts are OBIS/COSEM, MDFF's unit, quality, and interval information, and each country's schemes on consent, explanation, and oversight.[^std-obis][^std-cosem][^au-mdff][^au-derived][^kr-adm][^kr-ai]

### 6.2 Original JSON Example

The following is a **fictitious example of interval energy**. Do not unconditionally assign a cumulative register's OBIS code; map it only after the meaning of the original item has been determined. As a design option to avoid rounding errors in monetary amounts and energy, values are represented as decimal strings.

```json
{
  "schema_version": "example-1",
  "record_id": "reading-example-001",
  "source": {
    "jurisdiction": "JP",
    "channel": "contracted_data_service",
    "source_schema_version": "provider-specific",
    "source_record_id": "source-example-001"
  },
  "reading": {
    "kind": "interval_energy",
    "interval_start": "2026-10-26T12:00:00+09:00",
    "interval_end": "2026-10-26T12:30:00+09:00",
    "source_time_basis": "Asia/Tokyo",
    "value_decimal": "0.420",
    "unit": "kWh",
    "direction": "grid_to_customer",
    "multiplier_already_applied": true,
    "quality": {
      "status": "measured",
      "source_code": "provider-specific",
      "revision": 1
    }
  },
  "authorization": {
    "basis": "consent",
    "evidence_id": "consent-example-001",
    "purpose": "usage_analysis",
    "expires_at": "2027-10-26T00:00:00+09:00"
  },
  "assessment": {
    "model_version": "example-model-1",
    "recommendation": "review_unusual_consumption",
    "human_review_status": "pending",
    "execution_permission": "none"
  }
}
```

**[Design proposal]** Even when an LLM is used to summarize anomalies, separate consumption aggregation, bill estimation, and multiplier application into testable calculation processes. Pass only the minimum necessary data to the LLM, and restrict tool calls, externally retrieved content, use for training, and offshore processing. Rather than asserting "electricity theft" or "fraud", the policy is to present a request for review together with the raw data, quality, and comparison conditions.

## 7. Pre-Rollout Checklist and Implications for Market Entry

The following are **practical proposals** derived from the survey results, not additional legal obligations.

1. **Secure the right to acquire data first.** In addition to consent, check for each path the provider's contract, the CDR participation model, association membership, KEPCO's business eligibility, etc. Do not use public statistics as a substitute for individual customer data.[^jp-smdsa][^au-representative][^kr-eds]
2. **Obtain the specifications of the actual data.** Verify the schema, measurement/provision interval, latency, time basis, quality, retransmission and correction, multipliers, and missing data. Do not consider a connection complete based only on a country name or the name of an international standard.[^std-cim][^au-mdff][^kr-planner]
3. **Separate contractual and statutory location requirements.** In India in particular, manage the AMISP adoption contract and CERT-In logs separately, and check customer-specific requirements in other countries as well.[^in-sbd][^in-cert]
4. **Assess AI applicability independently.** Check South Korea's high-impact AI and PIPA automated decisions, and Australia's transparency requirements that include decision support. Do not treat human approval as a universal exemption.[^kr-ai][^kr-adm][^au-adm]
5. **Start read-only.** Limit the scope to bill estimation, anomaly candidates, and explanations, and add bill finalization, disconnection, and control only after completing a separate applicability assessment.[^au-api][^std-62443]
6. **Verify deletion, consent withdrawal, and incidents in operation.** Define the processing scope to include not only raw data but also derived inferences, caches, prompts, sub-contractors, and audit evidence.[^au-derived][^au-safeguards][^jp-offshore][^kr-pipa]

**Assessment of entry paths:** This is not a ranking by market size or profitability. Based on the clarity of the schemes confirmed, it is relatively easy to define PoC acquisition paths starting from the B-route/association in Japan and from the CDR in Australia, although each involves burdens related to devices, membership, eligibility, and contracts. We propose emphasizing consent-based operator integration and AI classification in South Korea, DISCOM procurement and in-country operation in India, and, in Singapore, first reaching an individual connection agreement with the data provider.[^jp-broute][^jp-smdsa][^au-representative][^kr-eds][^kr-ai][^in-sbd][^sg-code]

## 8. Confidence Assessment: Confidence Levels and Open Issues

| Rating | Subject | Basis and limits of the survey |
|---|---|---|
| High | Role distinctions among the IEC 62056 layers, CIM, 27019, 27701, and 42001/23894 | Public summaries from IEC/ISO/ECHONET were referenced in the final check. Not a verification of every clause of the paid standard texts. |
| High | Australian MDFF records and 5/15/30 minutes | Confirmed by extracting the PDF text. The applicable version and contract conditions in an actual project are separate. |
| High | India's CERT-In, AMISP in-country hosting, and DPDP phased commencement | Official PDF texts extracted. For the date discrepancy between the Gazette and PIB, the Gazette wording takes precedence. |
| High | Cited provisions of South Korea's PIPA and AI Basic Act, and the granularity in the PowerPlanner manual | Confirmed through statute article pages and the official manual. Not generalized to all KEPCO implementations. |
| Medium | Japan's schemes and current B-route implementation | The schemes, the 2022 edition text, and the 2025 association materials were checked. The latest B-route edition and company-specific conditions are not finalized. |
| Medium | Singapore metering connection | The existence of the Metering Code and the 30-minute consumer values were confirmed. The full current code text and the conditions for third-party APIs are insufficiently verified. |
| Needs further verification | Completeness of the latest amendments, details of India's BIS/CEA, South Korea's KS/ISMS, Australia's regional law applicability, SG breach thresholds, etc. | The original texts could not be confirmed due to access restrictions, search failures, or limited scope. |

**Claims explicitly not adopted:** This report does not adopt the following: the unverified B-route version 5.1 in Japan; assertions about a "C-route"; the description of IS 16444 Part 2 as a communication standard; standalone ISMS certification under 27019; uniform 3-year retention of all data in Japan; SG's 3 calendar days = 72 hours; Australian cloud being uniformly outside SOCI; all power-related AI in South Korea being high-impact; and all substantive obligations of India's DPDP Act being in force.

**Assumptions and reservations:** This report assumes usage history linked to individual households and small customers, an advisory focus, and a third-party or outsourced service. The applicability assessment changes for factory-only data, the public sector, state secrets, grid control, or combination with medical or financial information. This report does not exhaustively prove the absence of rules, applicability to all operators, or whether a specific cloud can be used, and it does not provide a final legal opinion or conformity certification.

## 9. Sources and Footnotes

Laws and official documents are cited by article/chapter/page, and code specifications by the confirmed commit, file, and lines. Web pages are not given code line numbers. Where the retrieval path was an archived copy, a public summary, or partial confirmation, this is noted.

[^std-obis]: IEC, **IEC 62056-6-1:2023 — Object Identification System (OBIS)**, public Scope. [Official standard page](https://webstore.iec.ch/en/publication/67916).
[^std-cosem]: IEC, **IEC 62056-6-2:2023 — COSEM interface classes**, public Scope. [Official standard page](https://webstore.iec.ch/en/publication/67917).
[^std-app]: IEC, **IEC 62056-5-3:2023 — DLMS/COSEM application layer**, public Scope. [Official standard page](https://webstore.iec.ch/en/publication/67915).
[^std-cim]: IEC, **IEC 61968-9:2024 — Enterprise business function interfaces for utility operations — Interfaces for meter reading and control**, public Scope. Communication protocol details are out of scope. [Official standard page](https://webstore.iec.ch/en/publication/75041).
[^std-echonet]: ECHONET Consortium, **Going Global**, explanation of the international standardization of communication middleware and device objects. [Official page](https://echonet.jp/e-lite/english/global/).
[^std-market]: IEC, **IEC 62325-301:2018**, public summary of the CIM extensions for markets. [Official standard page](https://webstore.iec.ch/en/publication/31487).
[^std-61850]: IEC, **IEC 61850 series overview**. This survey mainly checked the structure of the series; the texts of individual parts are unverified. [Official portal](https://iec61850.dvl.iec.ch/what-is-61850/iec-series-overview/).
[^std-oiml]: OIML, **R 46-1/-2:2012 — Active electrical energy meters**, scope and requirements of the recommendation. [Official PDF](https://www.oiml.org/en/files/pdf_r/r046-1-2-e12.pdf). The latest editions of the individual IEC 62052/62053 parts are not determined in this survey.
[^std-62443]: ISA, **ISA/IEC 62443 series of standards**, role-based structure of the series. [Official explanation](https://www.isa.org/standards-and-publications/isa-standards/isa-iec-62443-series-of-standards).
[^std-62443-41]: IEC, **IEC 62443-4-1:2018 — Secure product development lifecycle requirements**, public summary. [Official standard page](https://webstore.iec.ch/en/publication/33615).
[^std-62443-42]: IEC, **IEC 62443-4-2:2019 — Technical security requirements for IACS components**, public summary. [Official standard page](https://webstore.iec.ch/en/publication/34421).
[^std-62443-33]: IEC, **IEC 62443-3-3:2013 — System security requirements and security levels**, public summary. [Official standard page](https://webstore.iec.ch/en/publication/7033).
[^std-62351]: IEC, **IEC 62351 series**, public series page. The latest editions of individual parts are not determined. [Official page](https://webstore.iec.ch/publication/6903).
[^std-27001]: ISO, **ISO/IEC 27001:2022**, official description of the ISMS requirements. [Official page](https://www.iso.org/standard/27001).
[^std-27019]: ISO, **ISO/IEC 27019:2024 — Guidelines for information security controls for the energy utility industry**, public summary; scope includes AMI. [Official standard page](https://www.iso.org/standard/85056.html).
[^std-27701]: ISO, **ISO/IEC 27701:2025**, Edition 2; the official description and FAQ explain it as a standalone MSS. [Official page](https://www.iso.org/standard/27701). For the description of the former 2019 edition as an extension standard, see the [former edition page](https://www.iso.org/standard/71670.html).
[^std-42001]: ISO, **ISO/IEC 42001:2023**, AIMS requirements. [Official page](https://www.iso.org/standard/42001).
[^std-23894]: ISO, **ISO/IEC 23894:2023 — Guidance on risk management**, public summary. [Official standard page](https://www.iso.org/standard/77304.html).
[^std-nist]: NIST, **AI Risk Management Framework**, voluntary framework. [Official page](https://www.nist.gov/itl/ai-risk-management-framework).
[^jp-broute]: Study Group on the Next-Generation Smart Meter System, **Operation Guidelines for the Smart Meter B-Route (Low-Voltage Smart Electricity Meters) for EMS and Aggregation Controllers, Version 5.0**, May 31, 2022, cover page, pp.3–5, etc. [Official PDF](https://www.meti.go.jp/shingikai/energy_environment/jisedai_smart_meter/pdf/20220531_2.pdf). Confirmed by text extraction. Not a guarantee of the latest edition.
[^jp-scheme]: Electricity and Gas Market Surveillance Commission, **On the Accreditation of Accredited Associations of Electricity User Information Users, etc.**, Material 5, pp.1–3, citing Articles 37-3 to 37-5 of the Electricity Business Act. [Official PDF](https://www.egc.meti.go.jp/activity/emsc/pdf/374_05_00.pdf).
[^jp-smdsa]: Electric Power Data Management Association, **On the Scheme for Third-Party Provision of Power Data**, Ouranos Ecosystem Trust Study Group, January 31, 2025, pp.2–6. [Officially published PDF](https://www.meti.go.jp/policy/mono_info_service/digital_architecture/ouranos/ouranos_trust/250131/siryo6.pdf). Because of live retrieval restrictions, the text was extracted from the [archived copy of May 15, 2025](https://web.archive.org/web/20250515200916/https://www.meti.go.jp/policy/mono_info_service/digital_architecture/ouranos/ouranos_trust/250131/siryo6.pdf).
[^jp-appi]: Personal Information Protection Commission, **Guidelines for the Act on the Protection of Personal Information (Volume on General Rules)**, 3-4-4 (Article 25), 3-5 (breaches etc.), 3-6 (third-party provision), etc. [Official text](https://www.ppc.go.jp/personalinfo/legal/guidelines_tsusoku/).
[^jp-offshore]: Personal Information Protection Commission, **Guidelines for the Act on the Protection of Personal Information (Volume on Provision to Third Parties in Foreign Countries)**, explanation of Article 28 of the Act. [Official text](https://www.ppc.go.jp/personalinfo/legal/guidelines_offshore/).
[^jp-ot]: Ministry of Economy, Trade and Industry, publication of the **Guide to Supply Chain Security Measures for Power Control Systems**, June 3, 2025. [Official announcement](https://www.meti.go.jp/press/2025/06/20250603001/20250603001.html).
[^jp-ai-guide]: Ministry of Internal Affairs and Communications and Ministry of Economy, Trade and Industry, **AI Guidelines for Business**, Introduction (non-binding soft law), human-centricity, etc. [Official PDF referenced in the survey](https://www.soumu.go.jp/main_content/001064279.pdf). Comprehensive confirmation of the latest edition is incomplete.
[^jp-ai-act]: Cabinet Office, **Act on Promotion of Research and Development and Utilization of AI-Related Technologies**, official guide to the legal framework. [Official page](https://www.cao.go.jp/cstp/ai/ai_act/ai_act.html).
[^sg-meter]: EMA/Open Electricity Market, **Rollout of Advanced Meters**, explanation of 30-minute metering and the SP app. [Official consumer page](https://www.openelectricitymarket.sg/residential/faqs/rollout-of-advanced-meters).
[^sg-code]: EMA, **Modifications to the Metering Code**, official amendment-related determination document, explaining the scope and minimum conditions of the code. [Official PDF](https://www.ema.gov.sg/content/dam/corporate/partnerships/consultations/modifications-to-the-metering-code-(15-oct-2021)/decision/EMA-Consultation-Final-Determination-2-Modifications-Metering-Code.pdf). Not a confirmation of all amendments to the full current code.
[^sg-pdpa]: Singapore Statutes Online, **Personal Data Protection Act 2012**, in particular Part 6 and s26. [Official statute](https://sso.agc.gov.sg/Act/PDPA2012). In the additional verification, the table of provisions was checked directly; full-text verification of individual requirements was limited.
[^sg-transfer]: PDPC, **Advisory Guidelines on Key Concepts in the PDPA — Chapter 19: Transfer Limitation Obligation**. [Official PDF](https://www.pdpc.gov.sg/-/media/files/pdpc/pdf-files/advisory-guidelines/ag-on-key-concepts/chapter-19-9-oct-2019.pdf). Do not confuse Chapter 19 with Section 26 of the Act. Detailed contractual requirements are subject to re-verification.
[^sg-breach]: PDPC, **Required to Notify the PDPC**, guidance on 3 calendar days and notification of individuals. [Official page](https://www.pdpc.gov.sg/required-to-notify-the-pdpc). The text was checked in the additional verification; verification of the specific scale thresholds against the original text is incomplete.
[^sg-cyber]: CSA, **Cybersecurity Act**, explanation of CII and the 2024 amendment. [Official explanation](https://www.csa.gov.sg/legislation/cybersecurity-act/).
[^sg-commencement]: Singapore Government Gazette, **Cybersecurity (Amendment) Act 2024 (Commencement) Notification 2025, S 677/2025**, published October 15, 2025; the listed provisions commence on October 31. [Gazette PDF](https://assets.egazette.gov.sg/2025/Legislative%20Supplements/Subsidiary%20Legislation%20Supplement/677.pdf).
[^sg-ai]: AI Verify Foundation, **AI Verify Testing Framework**, voluntary testing and process checks. [Official page](https://aiverifyfoundation.sg/tools/ai-verify-testing-framework/).
[^in-sbd]: REC, **AMISP Standard Bidding Document v4**, pp.170–171 (2.3.2/2.4), p.191 (2.7.3.1), p.193 (2.7.3.3.4). [Official PDF](https://recindia.nic.in/uploads/files/AMISP-SBDV4.pdf). Confirmed by extracting the text of the 411-page PDF. Distinguishes the HES's IS 15959 reference from MDM use.
[^in-cert]: CERT-In, **Directions under section 70B(6) of the Information Technology Act, 2000**, April 28, 2022, (ii) reporting, (iv) logs, and the effective-date provision at the end. [Official PDF](https://www.cert-in.org.in/PDF/CERT-In_Directions_70B_28.04.2022.pdf).
[^in-cea]: Government of India/PIB, announcement on cybersecurity measures in the power sector. [Official announcement](https://pib.gov.in/PressReleasePage.aspx?PRID=2202421). A supplementary source confirming the existence of the CEA guidelines; it is not used as a substitute for verifying every clause of the 2021 text.
[^in-commencement]: MeitY, **DPDP Act commencement notification**, November 13, 2025, labeled G.S.R.843(E) in the obtained PDF, phased commencement (a)–(c). [Official PDF](https://www.meity.gov.in/static/uploads/2025/11/c56ceae6c383460ca69577428d36828b.pdf). Reported based on text extraction. The Gazette publication date takes precedence as the starting point.
[^in-rules]: MeitY, **Digital Personal Data Protection Rules, 2025**, G.S.R.846(E), November 13, 2025, Rule 1(2)–(4). [Official PDF](https://www.meity.gov.in/static/uploads/2025/11/53450e6e5dc0bfa85ebd78686cadad39.pdf). The difference in date notation from the PIB [explainer of November 17, 2025](https://static.pib.gov.in/WriteReadData/specificdocs/documents/2025/nov/doc20251117695301.pdf) is reserved in the main text.
[^in-act]: MeitY, **Digital Personal Data Protection Act, 2023**, ss8–10, etc. [Official PDF](https://www.meity.gov.in/static/uploads/2025/11/2bf1f0e9f04e6fb4f8fef35e82c42aa5.pdf).
[^au-mdff]: AEMO, **MDFF Specification NEM12 & NEM13 v2.7**, effective 1 December 2025, §1.1, §4.1–4.7, §5.1 and 5.3, pp.5 and 9–19. [Official PDF](https://aemo.com.au/-/media/files/electricity/nem/retail_and_metering/market_settlement_and_transfer_solutions/2025/mdff-specification-nem12-nem13-v27.pdf). Confirmed by PDF text extraction.
[^au-api]: [ConsumerDataStandardsAustralia/standards](https://github.com/ConsumerDataStandardsAustralia/standards), indexed commit **45f31a807cf6770456eb26aa2c68003d634ea53c**, `slate/source/includes/endpoint-version-schedule/includes/_energy-dh.md:13–38`. [API table pinned to the commit](https://github.com/ConsumerDataStandardsAustralia/standards/blob/45f31a807cf6770456eb26aa2c68003d634ea53c/slate/source/includes/endpoint-version-schedule/includes/_energy-dh.md#L13-L38). In the final check, the actual file at the same commit was also retrieved. Not synonymous with the latest version in production in the market.
[^au-nem]: AEMO, **About the National Electricity Market**. [Official page](https://aemo.com.au/energy-systems/electricity/national-electricity-market-nem/about-the-national-electricity-market-nem). In this survey, direct retrieval of the text failed with a 403, and the regional details remain unverified.
[^au-cdr]: Federal Register of Legislation, **Competition and Consumer (Consumer Data Right) Rules 2020**, F2020L00094. [Official legislation](https://www.legislation.gov.au/F2020L00094/latest/text). Direct extraction of all provisions is incomplete, so refer also to the OAIC materials below for specific obligations.
[^au-representative]: OAIC, **CDR representative model: privacy obligations of a CDR principal**, explanation of the written contract between a non-accredited representative and an unrestricted accredited person. [Official explanation](https://www.oaic.gov.au/consumer-data-right/consumer-data-right-guidance-for-business/privacy-obligations/cdr-representative-model-privacy-obligations-of-a-cdr-principal).
[^au-safeguards]: OAIC, **CDR Privacy Safeguard Guidelines**, Chapters 8, 11, and 12. [Official guidelines](https://www.oaic.gov.au/consumer-data-right/consumer-data-right-guidance-for-business/consumer-data-right-privacy-safeguard-guidelines).
[^au-derived]: OAIC, **Chapter B: Key concepts**, version 5.0, November 2023, definitions of CDR data and derived CDR data. [Official PDF](https://www.oaic.gov.au/__data/assets/pdf_file/0009/111141/V5-Chapter-B-Key-concepts.pdf).
[^au-soci-cloud]: CISC, **SOCI Act 2018 — Data storage and processing**, conditions for a critical asset. [Official explanation](https://www.cisc.gov.au/information-for-your-industry/data-storage-and-processing/legislation-regulation-and-compliance/soci-act-2018).
[^au-soci-report]: CISC, **General Guidance for Critical Infrastructure Assets/SOCI obligations**, April 2025, 12 hours/72 hours for Mandatory Cyber Incident Reporting. [Official PDF](https://www.cisc.gov.au/resources-subsite/Documents/cisc-factsheet-soci-obligations.pdf).
[^au-adm]: OAIC, **New resources on transparency for use of AI and automated decision-making**, September 30, 2026, commencing December 10, 2026, explanation for APP entities. [Official announcement](https://www.oaic.gov.au/news/media-centre/new-resources-on-transparency-for-use-of-ai-and-automated-decision-making).
[^kr-planner]: KEPCO, **파워플래너 사용자 안내서** (PowerPlanner User Guide), 2024 edition, p.4 and p.7, 시간대별 고압/저압 (time-of-day usage, high/low voltage). [Official manual PDF](https://pp.kepco.co.kr/files/manual/powerplanner_web.pdf?v=20240124). A service description, not the internal measurement specification of all AMI.
[^kr-registration]: KEPCO, **파워플래너 서비스 가입방법(WEB)** (How to Sign Up for the PowerPlanner Service (WEB)), procedure for customer number/meter number and mobile phone authentication. [Official PDF](https://pp.kepco.co.kr/files/manual/custno_info.pdf?v=20210407).
[^kr-eds]: KEPCO, **EN:TER 에너지마켓플레이스** (EN:TER Energy Marketplace), guide to 전력데이터서비스 (power data services). [Official portal](https://www.en-ter.co.kr), [EDS-Market](https://edsm.kepco.co.kr). The entry points and service categories were confirmed. The complete public schema of the third-party API and all contract conditions were not obtained.
[^kr-statistics]: KEPCO, **전력데이터 개방포털** (Power Data Open Portal), guide to regional electricity statistics. [Official portal](https://bigdata.kepco.co.kr/cmsmain.do?scode=S01&pcode=main).
[^kr-pipa]: Korea Law Information Center, **개인정보 보호법** (Personal Information Protection Act, PIPA), Article 26, Article 28-8, etc. [Version of the statute surveyed](https://www.law.go.kr/LSW/lsInfoP.do?lsiSeq=283839).
[^kr-legal-basis]: PIPA **Article 15(1)1, 2, and 4**, consent, law, and contract. [Official provision](https://www.law.go.kr/LSW/lsSideInfoP.do?lsiSeq=283839&joNo=0015&joBrNo=00&docCls=jo&urlMode=lsScJoRltInfoR).
[^kr-adm]: PIPA **Article 37-2**, refusal, explanation, etc. regarding automated decisions. [Official provision](https://www.law.go.kr/LSW/lsSideInfoP.do?lsiSeq=283839&joNo=0037&joBrNo=02&docCls=jo&urlMode=lsScJoRltInfoR).
[^kr-breach-person]: PIPA Enforcement Decree **Article 39**, notification of individuals. [Official provision](https://www.law.go.kr/LSW/lsSideInfoP.do?lsiSeq=289537&joNo=0039&joBrNo=00&docCls=jo&urlMode=lsScJoRltInfoR).
[^kr-breach-regulator]: PIPA Enforcement Decree **Article 40**, conditions for reporting to the authority. [Official provision](https://www.law.go.kr/LSW/lsSideInfoP.do?lsiSeq=289537&joNo=0040&joBrNo=00&docCls=jo&urlMode=lsScJoRltInfoR).
[^kr-ai]: Korea Law Information Center, **인공지능 발전과 신뢰 기반 조성 등에 관한 기본법** (Framework Act on the Development of Artificial Intelligence and the Establishment of a Foundation for Trust; AI Basic Act), Act No. 21311, indicated as taking effect on January 22, 2026, Article 2(4), Article 31, and Articles 33–35. [Statute text](https://www.law.go.kr/LSW/lsInfoP.do?lsiSeq=282791), [definitions provision](https://www.law.go.kr/LSW/lsSideInfoP.do?lsiSeq=282791&joNo=0002&joBrNo=00&docCls=jo&urlMode=lsScJoRltInfoR).
[^kr-ai-decree]: **Enforcement Decree of the AI Basic Act**, version surveyed indicated as taking effect on August 20, 2026, Article 27, etc. [Official text](https://www.law.go.kr/LSW/lsInfoP.do?lsiSeq=288781). Not a comprehensive confirmation of grace periods and transitional measures.
[^kr-ciip]: Korea Law Information Center, **정보통신기반 보호법** (Act on the Protection of Information and Communications Infrastructure), Articles 8–13, etc., designation of facilities and protection obligations. [Version of the statute surveyed](https://www.law.go.kr/LSW/lsInfoP.do?lsiSeq=259005).
