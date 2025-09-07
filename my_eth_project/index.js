// index.js (ESM)
import express from "express";
import dotenv from "dotenv";
import { ethers } from "ethers";
import fs from "fs";
import path from "path";
import { fileURLToPath } from "url";

dotenv.config();

// -------- Resolve __dirname in ESM --------
const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

// -------- Load env vars --------
const {
  RPC_URL,
  CONTRACT_ADDRESS,
  SERVER_PRIVATE_KEY,
  PORT = 4000,
} = process.env;

if (!RPC_URL || !CONTRACT_ADDRESS || !SERVER_PRIVATE_KEY) {
  console.error(
    "❌ Missing required env vars: RPC_URL, CONTRACT_ADDRESS, SERVER_PRIVATE_KEY"
  );
  process.exit(1);
}

// -------- Load ABI --------
const artifactPath = path.join(
  __dirname,
  "artifacts",
  "contracts",
  "DonationCampaigns.sol",
  "DonationCampaigns.json"
);

if (!fs.existsSync(artifactPath)) {
  console.error(`❌ ABI not found at ${artifactPath}`);
  process.exit(1);
}

const artifact = JSON.parse(fs.readFileSync(artifactPath, "utf8"));
const abi = artifact.abi;

// -------- Setup Provider & Wallet --------
const provider = new ethers.JsonRpcProvider(RPC_URL);
const wallet = new ethers.Wallet(SERVER_PRIVATE_KEY, provider);
const contract = new ethers.Contract(CONTRACT_ADDRESS, abi, wallet);

// -------- Express App --------
const app = express();
app.use(express.json());

/**
 * 1. Create Campaign
 * POST /create-campaign
 */
app.post("/create-campaign", async (req, res) => {
  try {
    const { title, descriptionURI, goal, deadline, fundingType } = req.body;

    // convert goal from ETH to wei
    const goalInWei = ethers.parseEther(goal.toString());

    const tx = await contract.createCampaign(
      title,
      descriptionURI,
      goalInWei,
      deadline,
      fundingType // must be a number matching enum in contract
    );

    await tx.wait();
    res.json({ message: "Campaign created successfully", txHash: tx.hash });
  } catch (err) {
    console.error("❌ Error in /create-campaign:", err);
    res.status(500).json({ error: err.message });
  }
});

/**
 * 2. Donate
 * POST /donate
 */
app.post("/donate", async (req, res) => {
  try {
    const { campaignId, amount } = req.body;
    const tx = await contract.donate(campaignId, {
      value: ethers.parseEther(amount.toString()),
    });
    await tx.wait();
    res.json({ success: true, txHash: tx.hash });
  } catch (err) {
    console.error("❌ Error in /donate:", err);
    res.status(500).json({ error: err.message });
  }
});

/**
 * 3. Get Campaign
 * GET /campaign/:id
 */
app.get("/campaign/:id", async (req, res) => {
  try {
    const campaign = await contract.getCampaign(req.params.id);
    res.json({ success: true, campaign });
  } catch (err) {
    console.error("❌ Error in /campaign/:id:", err);
    res.status(500).json({ error: err.message });
  }
});

// -------- Start server --------
app.listen(PORT, () => {
  console.log(`🚀 Server running at http://localhost:${PORT}`);
});
