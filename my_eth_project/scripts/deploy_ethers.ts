import { network } from "hardhat";

async function main() {
  const { ethers } = await network.connect();

  // deploy by contract name (uses the first signer by default)
  const DonationCampaigns = await ethers.deployContract("DonationCampaigns", [
    /* constructor args */
  ]);

  // In ethers plugin, deployed instance may expose .target or .address depending on version:
  console.log(
    "Deployed DonationCampaigns at",
    DonationCampaigns.target ?? DonationCampaigns.address
  );
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
